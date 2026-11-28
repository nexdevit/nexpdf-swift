// swift-tools-version: 5.9
// NexPDF for iOS and macOS. Build the core first: scripts/build-ios-xcframework.sh (it copies
// NexPdfCore.xcframework here).
import PackageDescription

let package = Package(
    name: "NexPdf",
    platforms: [.iOS(.v15), .macOS(.v13)],
    products: [
        .library(name: "NexPdf", targets: ["NexPdf"]),
        // The ready-made reader UI (SwiftUI, iOS), configured with sdks/ui-config/schema.json.
        .library(name: "NexPdfUI", targets: ["NexPdfUI"]),
    ],
    targets: [
        .binaryTarget(name: "NexPdfCore", path: "NexPdfCore.xcframework"),
        .target(name: "NexPdf", dependencies: ["NexPdfCore"], path: "Sources/NexPdf"),
        .target(name: "NexPdfUI", dependencies: ["NexPdf"], path: "Sources/NexPdfUI"),
        .testTarget(name: "NexPdfTests", dependencies: ["NexPdf"], path: "Tests/NexPdfTests"),
    ]
)
