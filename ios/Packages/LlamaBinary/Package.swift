// swift-tools-version:5.9
import PackageDescription

// llama.cpp b12977 iOS xcframework (device + simulator), produced by ios/build-llama.sh.
let package = Package(
    name: "LlamaBinary",
    products: [.library(name: "LlamaBinary", targets: ["llama"])],
    targets: [.binaryTarget(name: "llama", path: "llama.xcframework")]
)
