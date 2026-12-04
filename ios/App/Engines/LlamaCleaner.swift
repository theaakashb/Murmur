import Foundation
import llama

enum LlamaCleanerError: Error { case notLoaded, loadFailed, contextFailed, tooLong, decodeFailed }

/// Murmur Cleanup 1.2B on llama.cpp, with the Windows helper's prompt: system line, header lines (PromptHeader), ChatML, greedy sampling,
/// a 512-token input cap (counted on the plain string) and 512 output tokens. One request at a time on a private serial queue.
final class LlamaCleaner: CleanupEngine, @unchecked Sendable {
    static let maximumInputTokens = 512, maximumOutputTokens = 512
    static let system = "Clean up this dictation."

    /// Dictionary terms for the `[vocab:]` header line.
    var terms: [String] = []

    private let queue = DispatchQueue(label: "cc.clouddev.murmur.llama", qos: .userInitiated)
    private var model: OpaquePointer?, context: OpaquePointer?, vocab: OpaquePointer?
    private var threads = 0, loadSec = 0.0

    /// Loads the GGUF. `gpuLayers` 0 is CPU-only (the only path that survives the background); a large value offloads every layer to Metal.
    func load(model url: URL, gpuLayers: Int) async throws {
        try await run { [self] in
            freeNow()
            let started = Date()
            llama_log_set({ _, _, _ in }, nil)
            llama_backend_init()
            var mp = llama_model_default_params()
            mp.n_gpu_layers = Int32(gpuLayers)
            guard let m = llama_model_load_from_file(url.path, mp) else { throw LlamaCleanerError.loadFailed }
            // Performance cores only: the efficiency cores slow a synchronised matrix multiply down.
            var perf: Int32 = 0; var size = MemoryLayout<Int32>.size
            sysctlbyname("hw.perflevel0.physicalcpu", &perf, &size, nil, 0)
            threads = max(1, min(8, perf > 0 ? Int(perf) : ProcessInfo.processInfo.activeProcessorCount - 2))
            var cp = llama_context_default_params()
            cp.n_ctx = 2048
            cp.n_threads = Int32(threads); cp.n_threads_batch = Int32(threads)
            guard let c = llama_init_from_model(m, cp) else { llama_model_free(m); throw LlamaCleanerError.contextFailed }
            model = m; context = c; vocab = llama_model_get_vocab(m)
            loadSec = Date().timeIntervalSince(started)
        }
    }

    func clean(_ text: String, style: Style) async throws -> (String, CleanupStats) {
        try await run { [self] in try generate(text, style: style) }
    }

    func unload() { queue.async { [self] in freeNow() } }

    private func run<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            queue.async { cont.resume(with: Result { try work() }) }
        }
    }

    private func freeNow() {
        if let context { llama_free(context) }
        if let model { llama_model_free(model) }
        model = nil; context = nil; vocab = nil
    }

    /// `special` is add-BOS plus parsing `<|im_start|>`-style tokens; the cap is counted on the plain string with neither, as the Windows helper does.
    private func tokenize(_ s: String, special: Bool) -> [llama_token] {
        let n = s.utf8.count + 8
        var tokens = [llama_token](repeating: 0, count: n)
        let count = llama_tokenize(vocab, s, Int32(s.utf8.count), &tokens, Int32(n), special, special)
        return count < 0 ? [] : Array(tokens.prefix(Int(count)))
    }

    private func piece(_ token: llama_token) -> [UInt8] {
        var buf = [CChar](repeating: 0, count: 32)
        var n = llama_token_to_piece(vocab, token, &buf, Int32(buf.count), 0, false)
        if n < 0 { buf = [CChar](repeating: 0, count: Int(-n)); n = llama_token_to_piece(vocab, token, &buf, Int32(buf.count), 0, false) }
        return buf.prefix(Int(max(n, 0))).map { UInt8(bitPattern: $0) }
    }

    private func generate(_ text: String, style: Style) throws -> (String, CleanupStats) {
        guard let context, vocab != nil else { throw LlamaCleanerError.notLoaded }
        let header = PromptHeader.make(tone: style == .professional ? "formal" : "casual", mode: "", terms: terms, selected: "", clipboard: "", window: "")
        let prompt = header + text
        guard tokenize(Self.system + "\n" + prompt, special: false).count <= Self.maximumInputTokens else { throw LlamaCleanerError.tooLong }
        // LFM2.5's chat template without its leading BOS: the GGUF sets add_bos_token, so tokenizing adds it.
        let chat = "<|im_start|>system\n\(Self.system)<|im_end|>\n<|im_start|>user\n\(prompt)<|im_end|>\n<|im_start|>assistant\n"
        let input = tokenize(chat, special: true)
        guard !input.isEmpty else { throw LlamaCleanerError.decodeFailed }

        llama_memory_clear(llama_get_memory(context), true) // a fresh context per request, as on Windows
        let batch = llama_batch_ext_init(context)
        defer { llama_batch_ext_free(batch) }
        let sampler = llama_sampler_chain_init(llama_sampler_chain_default_params())
        llama_sampler_chain_add(sampler, llama_sampler_init_greedy())
        defer { llama_sampler_free(sampler) }

        func add(_ token: llama_token, at position: Int32, logits: Bool) {
            let index = llama_batch_ext_add_token(batch, 0, token)
            var pos = position
            llama_batch_ext_set_pos(batch, index, &pos)
            llama_batch_ext_set_output_logits(batch, index, logits)
        }

        var stats = CleanupStats()
        stats.loadSec = loadSec; stats.threads = threads
        let start = Date()
        llama_batch_ext_clear(batch)
        for (i, token) in input.enumerated() { add(token, at: Int32(i), logits: i == input.count - 1) }
        guard llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch) == 0 else { throw LlamaCleanerError.decodeFailed }
        let promptDone = Date()
        stats.promptTPS = Double(input.count) / max(promptDone.timeIntervalSince(start), 1e-9)

        var bytes: [UInt8] = [], generated = 0, position = Int32(input.count)
        var firstToken: Date?
        while generated < Self.maximumOutputTokens {
            let token = llama_sampler_sample(sampler, context, -1)
            if firstToken == nil { firstToken = Date() }
            if llama_vocab_is_eog(vocab, token) { break }
            bytes += piece(token); generated += 1
            llama_batch_ext_clear(batch)
            add(token, at: position, logits: true); position += 1
            guard llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch) == 0 else { throw LlamaCleanerError.decodeFailed }
        }
        let end = Date()
        stats.firstTokenSec = (firstToken ?? end).timeIntervalSince(start)
        stats.genTPS = Double(generated) / max(end.timeIntervalSince(promptDone), 1e-9)
        stats.totalSec = end.timeIntervalSince(start)
        return (String(decoding: bytes, as: UTF8.self), stats)
    }
}
