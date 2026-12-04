// swift-tools-version:5.9
import PackageDescription

// The official llama.cpp release xcframework (iOS device + macOS slices), pinned by tag and checksum.
let package = Package(
    name: "LlamaBinary",
    products: [.library(name: "LlamaBinary", targets: ["llama"])],
    targets: [
        .binaryTarget(
            name: "llama",
            url: "https://github.com/ggml-org/llama.cpp/releases/download/b12977/llama-b12977-xcframework.zip",
            checksum: "d67f2446d7ba353cd7145f4fc5ff36f1b92698334ee1fefed81de4bacfbad322")
    ]
)
