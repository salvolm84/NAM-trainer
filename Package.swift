// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NAMBatchTrainer",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "NAMBatchTrainer",
            // nam_worker.py is copied into the .app's Contents/Resources by
            // scripts/build_app.sh (not via SwiftPM resources, which would put an
            // extra bundle in the .app root and break code signing).
            exclude: ["Resources"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
