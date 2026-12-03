# CocoaPods for apps (and React Native / Flutter plugins) that do not use Swift Package Manager.
# Build the core first: scripts/build-ios-xcframework.sh (it copies NexPdfCore.xcframework here).
Pod::Spec.new do |s|
  s.name          = "NexPdf"
  s.version       = "1.1.1"
  s.summary       = "NexPDF core for iOS: view, annotate, fill forms, sign, redact, OCR and convert PDFs"
  s.license       = { :type => "Commercial" }
  s.authors       = "NexPDF"
  s.homepage      = "https://nexpdf.dev"
  s.source        = { :path => "." }
  # iOS (and Mac Catalyst) and macOS: the xcframework has a slice for each.
  s.platforms     = { :ios => "15.0", :osx => "13.0" }
  s.swift_version = "5.9"
  s.source_files  = "Sources/NexPdf/**/*.swift"
  s.vendored_frameworks = "NexPdfCore.xcframework"
  s.preserve_paths = "NexPdfCore.xcframework"
end
