# The ready-made reader UI (SwiftUI), configured with sdks/ui-config/schema.json.
Pod::Spec.new do |s|
  s.name          = "NexPdfUI"
  s.version       = "1.1.1"
  s.summary       = "NexPDF reader UI for iOS, customised with the shared NexPDF UI configuration"
  s.license       = { :type => "Commercial" }
  s.authors       = "NexPDF"
  s.homepage      = "https://nexpdf.dev"
  s.source        = { :path => "." }
  s.platforms     = { :ios => "15.0" }
  s.swift_version = "5.9"
  s.source_files  = "Sources/NexPdfUI/**/*.swift"
  s.dependency "NexPdf", s.version.to_s
end
