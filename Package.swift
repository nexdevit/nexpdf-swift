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
        .binaryTarget(name: "NexPdfCore", url: "https://github.com/nexdevit/nexpdf-swift/releases/download/v1.0.1/NexPdfCore.xcframework.zip", checksum: "680727faababc5a80fcc71c03a7a3b4d8edcb12d3379c10504aa6f5c373de947"),
        .target(name: "NexPdf", dependencies: ["NexPdfCore"], path: "Sources/NexPdf"),
        .target(name: "NexPdfUI", dependencies: ["NexPdf"], path: "Sources/NexPdfUI"),
        .testTarget(name: "NexPdfTests", dependencies: ["NexPdf"], path: "Tests/NexPdfTests"),
    ]
)
