// swift-tools-version: 5.9
// 上游 CodeEditTextView 0.12.1（MIT，commit d7ac3f11f22ec2e820187acce8f3a3fb7aa8ddec）的 vendored 副本。
// 本地差异：去掉 SwiftLint 构建插件与测试 target，并在文本布局中防止过期偏移越界。
// 升级时需重新检查并移植该修复。

import PackageDescription

let package = Package(
    name: "CodeEditTextView",
    platforms: [.macOS(.v13)],
    products: [
        .library(
            name: "CodeEditTextView",
            targets: ["CodeEditTextView"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/ChimeHQ/TextStory", from: "0.9.0"),
        .package(url: "https://github.com/apple/swift-collections.git", .upToNextMajor(from: "1.0.0")),
    ],
    targets: [
        .target(
            name: "CodeEditTextView",
            dependencies: [
                "TextStory",
                .product(name: "Collections", package: "swift-collections"),
                "CodeEditTextViewObjC",
            ]
        ),
        .target(
            name: "CodeEditTextViewObjC",
            publicHeadersPath: "include"
        ),
    ]
)
