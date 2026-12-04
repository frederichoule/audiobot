// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AudioBot",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "AudioBotCore", targets: ["AudioBotCore"]),
        .executable(name: "audiobot-cli", targets: ["audiobot-cli"]),
        .executable(name: "AudioBot", targets: ["AudioBotApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
    ],
    targets: [
        .target(name: "AudioBotCore"),
        .executableTarget(
            name: "audiobot-cli",
            dependencies: [
                "AudioBotCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            exclude: ["Info.plist"],
            linkerSettings: [
                // Embed an Info.plist so macOS shows usage strings for the microphone and system audio prompts.
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Sources/audiobot-cli/Info.plist",
                ]),
            ]
        ),
        // The menu bar app. scripts/build-app.sh wraps it in build/AudioBot.app with its Info.plist.
        .executableTarget(
            name: "AudioBotApp",
            dependencies: ["AudioBotCore"],
            exclude: ["Info.plist"]
        ),
        .testTarget(name: "AudioBotCoreTests", dependencies: ["AudioBotCore"]),
    ]
)
