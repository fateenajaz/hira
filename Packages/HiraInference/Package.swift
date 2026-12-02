// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "HiraInference",
    platforms: [.macOS(.v14)],
    products: [.library(name: "HiraInference", targets: ["llama"])],
    targets: [
        .binaryTarget(name: "llama",
                      url: "https://github.com/ggml-org/llama.cpp/releases/download/b12927/llama-b12927-xcframework.zip",
                      checksum: "e69ba6feaadf505bf2e3227704c8ee1af2a68a0243adf1a4f98dfce7a2361b9d")
    ]
)
