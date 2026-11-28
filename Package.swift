// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "DeskBuddy",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/gonzalezreal/swift-markdown-ui", from: "2.4.0"),
    ],
    targets: [
        .executableTarget(
            name: "DeskBuddy",
            dependencies: [
                .product(name: "MarkdownUI", package: "swift-markdown-ui"),
            ],
            path: "Sources/DeskBuddy",
            resources: [.copy("Resources/mascot")],
            linkerSettings: [.linkedFramework("Carbon")]
        ),
        .executableTarget(
            name: "DeskBuddyMCP",
            path: "Sources/DeskBuddyMCP"
        ),
        .testTarget(
            name: "DeskBuddyTests",
            dependencies: ["DeskBuddy"],
            path: "Tests/DeskBuddyTests"
        ),
    ]
)
