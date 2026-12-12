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
            resources: [.copy("Resources/mascot"), .copy("Resources/accessories"), .copy("Resources/Meetings"),
                        .copy("Resources/LocalSkills")],
            linkerSettings: [
                .linkedFramework("Carbon"),
                .linkedLibrary("sqlite3"),
            ]
        ),
        .executableTarget(
            name: "DeskBuddyMCP",
            path: "Sources/DeskBuddyMCP",
            // DECISIONS §3: MCP KHÔNG dùng AX — chỉ gọi app qua socket.
            linkerSettings: [
                .linkedLibrary("sqlite3"),
            ]
        ),
        .testTarget(
            name: "DeskBuddyTests",
            dependencies: ["DeskBuddy"],
            path: "Tests/DeskBuddyTests"
        ),
    ]
)
