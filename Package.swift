// swift-tools-version:5.9
import PackageDescription

// whisper.cpp and ggml come from Homebrew (`brew install whisper-cpp`).
let whisperPrefix = "/opt/homebrew/opt/whisper-cpp"
let ggmlPrefix = "/opt/homebrew/opt/ggml"

let package = Package(
    name: "Veu",
    platforms: [.macOS(.v14)],
    targets: [
        .systemLibrary(name: "CWhisper", path: "Sources/CWhisper"),
        .executableTarget(
            name: "Veu",
            dependencies: ["CWhisper"],
            path: "Sources/Veu",
            swiftSettings: [
                .unsafeFlags([
                    "-Xcc", "-I\(whisperPrefix)/include",
                    "-Xcc", "-I\(ggmlPrefix)/include",
                ])
            ],
            linkerSettings: [
                .unsafeFlags(["-L\(whisperPrefix)/lib", "-lwhisper", "-L\(ggmlPrefix)/lib", "-lggml", "-lggml-base"])
            ]
        ),
    ]
)
