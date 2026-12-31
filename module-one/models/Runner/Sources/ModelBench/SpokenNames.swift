import Foundation

/// File extensions, domain endings and dotfiles that mark a spoken file name or website ("check dot sh",
/// "example dot com"). Foundation only: the app's rules and tokenizer and the helper's BoostFilter share it.
enum SpokenNames {
    /// No single letters ("c", "r") and no everyday words that follow "dot" in speech.
    static let fileExtensions: Set<String> = [
        "sh", "zsh", "swift", "md", "json", "js", "ts", "tsx", "jsx", "mjs", "py", "rb", "rs", "cpp", "cs", "java", "kt",
        "html", "css", "scss", "txt", "pdf", "csv", "log", "yml", "yaml", "toml", "xml", "sql", "png", "jpg", "jpeg",
        "gif", "svg", "zip", "plist", "ini", "cfg", "conf", "docx", "xlsx", "pptx", "mp3", "mp4", "wav", "php", "vue", "dart", "lua",
    ]
    static let domainEndings: Set<String> = ["com", "org", "net", "io", "co", "ai", "dev", "app", "edu", "gov", "uk"]
    /// Spoken dotfiles, said as "dot" plus these words: "dot git ignore" -> ".gitignore".
    static let dotFiles: [[String]] = [["env"], ["git", "ignore"], ["gitignore"], ["zshrc"], ["bashrc"], ["npmrc"]]
    static let endings = fileExtensions.union(domainEndings)

    /// A site or ".js" name without a path, whose capitals are the writer's choice: "Cedar.io", "Node.js".
    static func ignoresCase(_ lower: String) -> Bool {
        !lower.contains("/") && lower.split(separator: ".").last.map { $0 == "js" || domainEndings.contains(String($0)) } == true
    }

    static func isNameChar(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" || c == "-" }

    /// The end of a written file name, path or domain starting at `i` ("app/check.sh", ".env", "example.com"),
    /// or nil. Its last dot segment must be a known ending or the whole name a dotfile.
    static func nameEnd(_ chars: [Character], _ i: Int) -> Int? {
        var j = i
        while j < chars.count, isNameChar(chars[j]) || ((chars[j] == "." || chars[j] == "/") && j + 1 < chars.count && isNameChar(chars[j + 1])) { j += 1 }
        // What a "-" or "/" adds after the ending is not part of the name: "Node.js-based", "Node.js/Express".
        while j > i, !isWritten(String(chars[i..<j])) {
            guard let cut = chars[i..<j].lastIndex(where: { $0 == "-" || $0 == "/" }) else { return nil }
            j = cut
        }
        return j > i ? j : nil
    }

    /// "check.sh", "app/check.sh", "example.com/pricing", ".gitignore".
    static func isWritten(_ s: String) -> Bool {
        guard !s.contains(where: \.isWhitespace) else { return false }
        let lower = s.lowercased()
        if lower.hasPrefix("."), dotFiles.contains(where: { $0.joined() == lower.dropFirst() }) { return true }
        guard let host = lower.split(separator: "/").last(where: { $0.contains(".") }), host.first != "." || host.dropFirst().contains(".") else { return false }
        guard let last = host.split(separator: ".").last, host.split(separator: ".").count >= 2 else { return false }
        // Only a site has a path after it.
        guard lower.hasSuffix(host) || domainEndings.contains(String(last)) else { return false }
        return endings.contains(String(last)) && !host.split(separator: ".").contains(where: \.isEmpty)
    }
}
