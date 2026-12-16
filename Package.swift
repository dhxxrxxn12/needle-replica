// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "NeedleReplica",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "NeedleReplica",
            path: "Sources/NeedleReplica"
        )
    ]
)
