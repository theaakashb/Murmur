// deps: ../module-one/models/Runner/Sources/ModelBench/SpokenNames
import Foundation

// Exports SpokenNames: the file extensions, domain endings, everyday endings and dotfiles that mark a spoken file name or website.
// Sets are sorted arrays; dotFiles keeps its order.
struct Export: Encodable { var fileExtensions: [String], domainEndings: [String], everydayEndings: [String], dotFiles: [[String]] }

@main struct Gen {
    static func main() throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        let e = Export(fileExtensions: SpokenNames.fileExtensions.sorted(), domainEndings: SpokenNames.domainEndings.sorted(), everydayEndings: SpokenNames.everydayEndings.sorted(), dotFiles: SpokenNames.dotFiles)
        print(String(decoding: try encoder.encode(e), as: UTF8.self))
    }
}
