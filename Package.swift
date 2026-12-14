// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "OllamaFloat",
    platforms: [.macOS(.v12)],
    products: [
        .executable(name: "OllamaFloat", targets: ["OllamaFloat"])
    ],
    targets: [
        .executableTarget(
            name: "OllamaFloat",
            linkerSettings: [
                .linkedFramework("Carbon")   // 全局热键 RegisterEventHotKey
            ]
        ),
        .testTarget(
            name: "OllamaFloatTests",
            dependencies: ["OllamaFloat"]
        ),
    ],
    // 使用 Swift 5 语言模式，规避 Swift 6 严格并发检查带来的无谓编译噪音
    swiftLanguageVersions: [.v5]
)
