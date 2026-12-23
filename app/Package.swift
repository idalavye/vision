// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Vision",
    platforms: [.macOS(.v15)],
    targets: [
        // The lead's own logic: spaces, sessions in them, the assistant's decisions and where its freedom ends. Plain
        // Foundation, no SwiftUI, so it is tested on its own.
        .target(name: "VisionLead", path: "Sources/VisionLead"),
        .executableTarget(name: "Vision", dependencies: ["VisionLead"], path: "Sources/Vision"),
        .testTarget(name: "VisionLeadTests", dependencies: ["VisionLead"], path: "Tests/VisionLeadTests"),
    ]
)
