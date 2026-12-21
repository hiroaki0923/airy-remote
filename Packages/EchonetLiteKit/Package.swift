// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EchonetLiteKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "EchonetLiteKit", targets: ["EchonetLiteKit"]),
        .library(name: "AiryKit", targets: ["AiryKit"]),
        .library(name: "FakeAiryCore", targets: ["FakeAiryCore"]),
        .executable(name: "fake-airy", targets: ["fake-airy"]),
    ],
    targets: [
        // ECHONET Lite のフレーム、プロパティマップ、UDP ソケット、トランスポートとクライアント。アプリと fake-airy が共有する
        .target(name: "EchonetLiteKit"),
        // 快適エアリー固有の層（0xF1 の読み書き、状態の解釈、識別、操作）。UI を持たない
        .target(name: "AiryKit", dependencies: ["EchonetLiteKit"]),
        // 偽のエアリーの振る舞いと、プロセス内の偽のトランスポート。ソケットを持たず、テストとアプリのデモから直接叩ける
        .target(name: "FakeAiryCore", dependencies: ["EchonetLiteKit"]),
        // UDP で応答する偽のエアリー（docs/airy-protocol.md「FakeAiry の要件」）
        .executableTarget(name: "fake-airy", dependencies: ["EchonetLiteKit", "FakeAiryCore"]),
        .testTarget(name: "EchonetLiteKitTests", dependencies: ["EchonetLiteKit"]),
        .testTarget(name: "AiryKitTests", dependencies: ["AiryKit", "EchonetLiteKit", "FakeAiryCore"]),
        .testTarget(name: "FakeAiryCoreTests", dependencies: ["FakeAiryCore", "EchonetLiteKit"]),
    ]
)
