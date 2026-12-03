// swift-tools-version: 5.9
// NexPDF for iOS, Mac Catalyst and macOS. Build the core first: scripts/build-ios-xcframework.sh
// (it copies NexPdfCore.xcframework here, with a slice for every platform below: iOS arm64, the
// simulator arm64 + x86_64, Mac Catalyst arm64 + x86_64 and macOS arm64 + x86_64).
import PackageDescription

let package = Package(
    name: "NexPdf",
    platforms: [.iOS(.v15), .macCatalyst(.v15), .macOS(.v13)],
    products: [
        .library(name: "NexPdf", targets: ["NexPdf"]),
        // The ready-made reader UI (SwiftUI, iOS), configured with sdks/ui-config/schema.json.
        .library(name: "NexPdfUI", targets: ["NexPdfUI"]),
    ],
    targets: [
        .binaryTarget(name: "NexPdfCore", url: "https://github.com/nexdevit/nexpdf-swift/releases/download/v1.1.1/NexPdfCore.xcframework.zip", checksum: "e179c1fac352fedc46e6775237109a682c8b0d82b4dc1f7663105d69bd630812"),
        .target(name: "NexPdf", dependencies: ["NexPdfCore"], path: "Sources/NexPdf"),
        .target(name: "NexPdfUI", dependencies: ["NexPdf"], path: "Sources/NexPdfUI"),
        .testTarget(name: "NexPdfTests", dependencies: ["NexPdf"], path: "Tests/NexPdfTests"),
    ]
)
