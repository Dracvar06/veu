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
        // Who speaks when (a cut-down copy, see Vendor/FluidAudio/README.md).
        .target(name: "FluidAudio", dependencies: ["FastClusterWrapper", "MachTaskSelfWrapper"],
                path: "Vendor/FluidAudio/FluidAudio", swiftSettings: [.define("Diarizer")]),
        .target(name: "FastClusterWrapper", path: "Vendor/FluidAudio/FastClusterWrapper", exclude: ["README.md"], publicHeadersPath: "include"),
        .target(name: "MachTaskSelfWrapper", path: "Vendor/FluidAudio/MachTaskSelfWrapper", publicHeadersPath: "include"),
        .executableTarget(
            name: "Veu",
            dependencies: ["CWhisper", "FluidAudio"],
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
    ],
    cxxLanguageStandard: .cxx17
)
