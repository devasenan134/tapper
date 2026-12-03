// swift-tools-version:5.9
import Foundation
import PackageDescription

// The sensor recorder (recorder/) is optional: the package builds
// without it.
let hasRecorder = FileManager.default.fileExists(atPath: Context.packageDirectory + "/recorder/Sources")

let package = Package(
    name: "Tapper",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "tapper-app", targets: ["tapper-app"]),
        .executable(name: "tapper-detect", targets: ["tapper-detect"]),
    ] + (hasRecorder ? [.executable(name: "tapper-rec", targets: ["tapper-rec"])] : []),
    targets: [
        // Sensor access + tap classifier, shared by everything below.
        .target(
            name: "TapperCore",
            path: "Sources/TapperCore",
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreGraphics"), .linkedFramework("AVFoundation"), .linkedFramework("CoreAudio")]
        ),
        // Menu-bar app.
        .executableTarget(
            name: "tapper-app",
            dependencies: ["TapperCore"],
            path: "Sources/TapperApp",
            linkerSettings: [.linkedFramework("AppKit")]
        ),
        // Command-line classifier: replay recordings or run live.
        .executableTarget(
            name: "tapper-detect",
            dependencies: ["TapperCore"],
            path: "Sources/tapper-detect"
        ),
    ] + (hasRecorder ? [
        // Sensor viewer / recorder (web UI).
        .executableTarget(
            name: "tapper-rec",
            dependencies: ["TapperCore"],
            path: "recorder/Sources/TapperRecorder",
            resources: [.copy("Web")],
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("Network"),
            ]
        ),
    ] : [])
)
