import Foundation
import MLX
import MLXLLM
import MLXLMCommon

// Managed local cleanup helper: one JSON object per line on stdin, one reply per line on stdout.
//   {"id":1,"text":"...","tone":"formal"|"casual","terms":["..."],"mode":"email"|"notes"|"prompt"?,"screen":{"selected":"...","clipboard":"...","window":"..."}?}  ->  {"id":1,"text":"..."} | {"id":1,"error":"too-long"|"failed"}
// No networking and no transcript logging. A fresh chat session per request, so nothing carries over.
// The header text is built here (PromptHeader.swift); the app sends the raw terms and screen fields.
// argv[1] is the verified model directory. The app owns cancellation by terminating this process.

let maximumInputTokens = 512   // Counted over system line, header and text; training rows stayed under 400 tokens.
let maximumOutputTokens = 512
let system = "Clean up this dictation."

func send(_ object: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
    FileHandle.standardOutput.write(data + Data("\n".utf8))
}

@main enum Main {
    static func main() async {
        guard CommandLine.arguments.count > 1 else { exit(2) }
        // MLX keeps freed GPU buffers, by default up to nearly all of RAM, and reuses one only for almost the same size. Every
        // text length left more behind: 1.4 GB after 20 dictations. 32 MB is as fast.
        Memory.cacheLimit = 32 << 20
        // The pinned mlx-swift-lm reads LFM2's FFN width only from block_ff_dim, but LFM2.5 configs carry intermediate_size
        // (fixed upstream in #528, which needs mlx-swift 0.33). Copy it over so the pinned LFM2 loads; drop with the next pin bump.
        await LLMTypeRegistry.shared.registerModelType("lfm2") { data in
            var json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            if json["block_ff_dim"] == nil { json["block_ff_dim"] = json["intermediate_size"] }
            return LFM2Model(try JSONDecoder().decode(LFM2Configuration.self, from: JSONSerialization.data(withJSONObject: json)))
        }
        let model: ModelContainer
        do { model = try await LLMModelFactory.shared.loadContainer(configuration: .init(directory: URL(fileURLWithPath: CommandLine.arguments[1]))) }
        catch { send(["ready": false]); exit(3) }
        send(["ready": true])
        while let line = readLine(strippingNewline: true) {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let id = object["id"] as? Int, let text = object["text"] as? String else { send(["id": -1, "error": "failed"]); continue }
            let screen = object["screen"] as? [String: String] ?? [:]
            let prompt = PromptHeader.make(tone: object["tone"] as? String ?? "casual", mode: object["mode"] as? String ?? "",
                                           terms: object["terms"] as? [String] ?? [], selected: screen["selected"] ?? "",
                                           clipboard: screen["clipboard"] ?? "", window: screen["window"] ?? "") + text
            let tokens = await model.perform { context in context.tokenizer.encode(text: system + "\n" + prompt).count }
            guard tokens <= maximumInputTokens else { send(["id": id, "error": "too-long"]); continue }
            let session = ChatSession(model, instructions: system, generateParameters: .init(maxTokens: maximumOutputTokens, temperature: 0),
                                      additionalContext: ["enable_thinking": false])
            do { send(["id": id, "text": try await session.respond(to: prompt)]) } catch { send(["id": id, "error": "failed"]) }
        }
    }
}
