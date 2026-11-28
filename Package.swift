// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "DeskBuddy",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "DeskBuddy",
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
