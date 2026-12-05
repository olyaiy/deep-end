// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "DeepWorkTimer",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(name: "DeepWorkTimer", path: "Sources/DeepWorkTimer"),
        // Small helper with Full Disk Access that switches Focus modes (see its main.swift).
        .executableTarget(name: "DeepWorkFocus", path: "Sources/DeepWorkFocus"),
        // Signs release zips for the updater; used by release.sh, not shipped in the app.
        .executableTarget(name: "DeepEndRelease", path: "Sources/DeepEndRelease"),
        // The Command Line Tools keep Swift Testing's macro plugin in its own folder.
        .testTarget(name: "DeepEndTests", dependencies: ["DeepWorkTimer"], path: "Tests",
                    swiftSettings: [.unsafeFlags(["-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"])]),
    ]
)
