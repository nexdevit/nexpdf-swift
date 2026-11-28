# NexPDF for iOS and macOS (Swift)

> This repository holds the open-source (MIT) bindings and viewer components of **NexPDF**, a commercial PDF SDK.
> The NexPDF engine it calls is proprietary and distributed separately as binaries; viewing works
> without a key, and every other feature needs a NexPDF license key. The engine for each release is
> attached to this repository's [Releases](../../releases). Synced from the NexPDF source tree at
> commit `9ac53e8`.


The NexPDF SDK for Swift on iOS 15+ and macOS 13+. The Rust core ships as `NexPdfCore.xcframework` (a static library plus `nexpdf.h`, exposed to Swift as the `CNexPdf` module). The package has two products. `NexPdf` is the API: every function of the C SDK is a method of `NexPdfDocument` or `NexPdf`, generated from `nexpdf.h`, with the same JSON options as the other SDKs. `NexPdfUI` is the ready-made SwiftUI reader, iOS only, configured with the shared UI configuration.

```swift
import NexPdf

try NexPdf.activateLicense(licenseXml)                 // platform "ios", app id = bundle id
let doc = try NexPdfDocument.open(url: fileURL)        // PDF, or .docx / .xlsx / .pptx (converted)
let png = try doc.renderPagePng(pageIndex: 0, dpi: 144)
let text = try doc.extractPageText(pageIndex: 0)
try doc.write(to: outURL)
```

## Build the core

```bash
scripts/build-ios-xcframework.sh
```

The script builds `nexpdf-ffi` for `aarch64-apple-ios`, `aarch64-apple-ios-sim`, `x86_64-apple-ios` and `aarch64-apple-darwin` and writes `target/ios/NexPdfCore.xcframework`. It then copies the xcframework to `sdks/swift/`, where the package and the pods vendor it. Install the Rust targets first:

```bash
rustup target add aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios aarch64-apple-darwin
```

## Add it to an app

**Swift Package Manager:** add `sdks/swift` as a local package, then depend on the `NexPdf` product and, for the reader, `NexPdfUI`. The iOS demo does this in its `project.yml`:

```yaml
packages:
  NexPdf:
    path: ../../swift
```

**CocoaPods:**

```ruby
pod 'NexPdf',   :path => '<NexPDF SDK>/sdks/swift'
pod 'NexPdfUI', :path => '<NexPDF SDK>/sdks/swift'
```

The React Native and Flutter plugins use these pods.

## Quick start

```swift
import NexPdf

let doc = try NexPdfDocument.open(data: pdfData, password: nil)
print(doc.pages, doc.pageSize(0))                      // page count, CGSize in points

let thumb = try doc.renderThumbPng(pageIndex: 0, maxDim: 256)
let hits = try doc.searchJson(query: "invoice")        // JSON text; NexPdf.json(_:) parses it

try doc.addAnnotation(pageIndex: 0, kind: "FreeText", colorHex: "#E5484D", opacity: 1,
                      contents: "Checked", llx: 72, lly: 700, urx: 300, ury: 720)
try doc.fillFormField(name: "name", value: "Ana Silva")
let report = try doc.ocr(optionsJson: #"{"languages":"por+eng"}"#)

let docx = try doc.toDocx()
let signed = try doc.signPkcs12(p12: p12Data, password: "secret", optionsJson: #"{"reason":"Approved"}"#)
```

Write signed bytes as they are: saving the document again breaks the signature.

## API

Every failing call throws `NexPdfError`. Its `message` comes from the core, and `isLicense` is true when the license lacks the module. Methods that end in `Json` return JSON text, and `NexPdf.json(_:)` parses it into Foundation objects. Coordinates are PDF user space (`llx, lly, urx, ury`).

| Area | `NexPdfDocument` |
|---|---|
| Open | `open(data:password:)`, `open(url:password:)`, `fromHtml(html:)`, `openOffice(data:)`, `openEbook(data:)`, `openImage(data:)`, `openBytesWithPassword(data:password:)` |
| Pages | `pages`, `pageSize(_:)`, `pageWidth(pageIndex:)`, `pageHeight(pageIndex:)`, `pageViewJson(pageIndex:)` |
| Render | `renderPagePng(pageIndex:dpi:)`, `renderThumbPng(pageIndex:maxDim:)` |
| Save | `saveBytes()`, `saveLinearized()`, `write(to:)`, `copy()` |
| Text and search | `extractPageText(pageIndex:)`, `extractMarkdown()`, `searchJson(query:)`, `askDocument(question:k:maxChars:)` |
| Convert | `toDocx()`, `toXlsx()`, `toPptx()`, `toHtml()`, `toJson()`, `toXml()`, `toCsv()`, `toRtf()`, `toReflowHtml(optionsJson:)`, `convertPdfa()`, `convertPdfx()` |
| Annotations | `addAnnotation(…)`, `addInk(…)`, `addLine(…)`, `annotationsJson(pageIndex:)`, `removeAnnotation(…)`, `moveAnnotation(…)`, `exportXfdf()`, `importXfdf(xfdf:)`, `flattenAnnotations(pageIndex:)`, `addImageStamp(…)`, `addMeasurement(page:json:)` |
| Forms | `formFieldsJson()`, `fillFormField(name:value:)`, `addFormField(…)`, `flattenForms()`, `recalculateForms()`, `exportFormJson()` / `importFormJson(json:)`, FDF and XFDF import and export |
| Content editing | `pageContentJson(page:)`, `editText(page:id:changeJson:)`, `addPageText(page:json:)`, `deleteContent(page:id:)`, `transformImage(…)`, `replaceImage(…)` |
| Page editing | `rotatePage`, `deletePage`, `duplicatePage`, `movePage(from:to:)`, `cropPage`, `addBlankPage`, `reversePages`, `extractPages(indices:)`, `appendDocument(other:)`, `insertImagePages(index:data:)` |
| Document | `metadataJson()`, `setMetadata(…)`, `outlinesJson()` / `setOutlinesJson(json:)`, `pageLabelsJson()`, `layersJson()`, attachments, `setPageBackground(…)`, `addWatermark(text:)`, `addHeaderFooter(…)`, `addBates(…)` |
| OCR | `ocr(optionsJson:)` (`engine`, `languages`, `dpi`, `pages`, `force`) |
| Security | `encryptAes256(userPw:ownerPw:)`, `encryptWithPermissions(…)`, `removePassword(password:)`, `securityJson()`, `applyRedaction(…)`, `redactMatches(query:mode:fillWhite:)` |
| Signatures | `signPades(signer:reason:location:)`, `signPkcs12(p12:password:optionsJson:)`, `prepareExternalSignature(cert:optionsJson:)`, `addInkSignature(…)` |
| Compare and optimise | `compareJson(b:dpi:)`, `compareOverlayPng(b:pageIndex:dpi:)`, `optimize()`, `subsetFonts()`, `trimMemory()` |

Library-wide functions on `NexPdf`: `version`, `activateLicense`, `licenseStatus`, `isLicensed(_:)`, `verifySignaturesJson(data:)`, `verifySignaturesWithRootsJson(data:rootsPem:)`, `pkcs12InfoJson(data:password:)`, `addLtv(data:)`, `externalSignatureData(…)`, `completeExternalSignature(…)`, `registerStandardFont(data:)`, `hasBundledFonts()`.

`NexPdfDocument` is not thread-safe. Use one document from one queue at a time, or work on a `copy()`.

## Ready-made reader (`NexPdfUI`, iOS)

```swift
import NexPdfUI

let config = try NexPdfUIConfiguration(json: #"{"modeConfig":{"availableModes":["viewer","annotations"]}}"#)
let controller = NexPdfReaderController()

NexPdfReaderView(document: pdfData, fileName: "contract.pdf", configuration: config, controller: controller) { event in
    if event.kind == .customItemTapped { print("tapped", event.data["id"] ?? "") }
}
```

- `NexPdfUIConfiguration` is the shared UI configuration (sdks/ui-config). Build it in code, or with `init(json:)`, `init(data:)` or `init(contentsOf:)`.
- `NexPdfReaderController` drives the reader from the app: `open(data:name:password:)`, `documentData()`, `setMode(_:)`, `goToPage(_:)` (1-based), `undo()`, `redo()`, `pageCount`, `currentPage`, `mode`, `fileName`.
- `NexPdfUIEvent` reports `documentLoaded`, `documentChanged`, `modeChanged`, `pageChanged`, `customItemTapped` and `closed`. Its `type` and `data` keys match the web SDK events.
- `NexPdfReaderViewController` is the UIKit wrapper, also built from configuration JSON with `init(document:fileName:configurationJSON:onEvent:)`. Presented modally, it shows a close button.

## Licensing

iOS keys are issued for platform `ios` and the app's bundle id. See licensing.

```swift
let xml = try String(contentsOf: Bundle.main.url(forResource: "nexpdf_license", withExtension: "xml")!, encoding: .utf8)
try NexPdf.activateLicense(xml)                        // appId defaults to Bundle.main.bundleIdentifier
if NexPdf.isLicensed("ocr") { … }
```

`activateLicense(_:appId:platform:)` returns 2 (licensed) or 1 (trial) and throws `NexPdfError` otherwise. The platform defaults to `ios` on iOS and `macos` on macOS. `NexPdf.licenseStatus` has `state`, `licensee`, `tier`, `modules`, `days_left` and `watermark`. Without a license, only viewing works and rendered pages carry a watermark.

## Requirements

- iOS 15 or macOS 13, Swift 5.9. `NexPdfUI` is iOS only.
- `NexPdfCore.xcframework` in `sdks/swift`, built with `scripts/build-ios-xcframework.sh`.
- The iOS demo app links with `OTHER_LDFLAGS = -lc++`.

## Tests and regenerating

`swift test` in `sdks/swift` runs `Tests/NexPdfTests` on macOS. Set `NEXPDF_LICENSE` to the path of a `macos` license file, and optionally `NEXPDF_APP_ID` (default `nexpdf-swift-tests`), to run the licensed round trip.

`Sources/NexPdf/Generated.swift` is generated from `nexpdf.h` by `scripts/gen_swift.py`. Do not edit it by hand.
