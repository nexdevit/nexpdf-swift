# NexPDF for iOS, Mac Catalyst and macOS (Swift)

> This repository holds the open-source (MIT) bindings and viewer components of **NexPDF**, a commercial PDF SDK.
> The NexPDF engine it calls is proprietary and distributed separately as binaries; viewing works
> without a key, and every other feature needs a NexPDF license key. The engine for each release is
> attached to this repository's [Releases](../../releases). Synced from the NexPDF source tree at
> commit `b61e37f`.


The NexPDF SDK for Swift on iOS 15+, Mac Catalyst 15+ and macOS 13+ (Apple silicon and Intel). The Rust core ships as `NexPdfCore.xcframework` (a static library plus `nexpdf.h`, exposed to Swift as the `CNexPdf` module). The package has two products. `NexPdf` is the API: every function of the C SDK is a method of `NexPdfDocument` or `NexPdf`, generated from `nexpdf.h`, with the same JSON options as the other SDKs. `NexPdfUI` is the ready-made SwiftUI reader, iOS only, configured with the shared UI configuration.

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

The script builds `nexpdf-ffi` for `aarch64-apple-ios`, `aarch64-apple-ios-sim`, `x86_64-apple-ios`, `aarch64-apple-ios-macabi`, `x86_64-apple-ios-macabi`, `aarch64-apple-darwin` and `x86_64-apple-darwin` (it adds the Rust targets with `rustup` when it can) and writes `target/ios/NexPdfCore.xcframework` with four slices: `ios-arm64`, `ios-arm64_x86_64-simulator`, `ios-arm64_x86_64-maccatalyst` and `macos-arm64_x86_64`, one for every platform `Package.swift` and the pods declare. It then copies the xcframework to `sdks/swift/`, where the package and the pods vendor it. To add the Rust targets by hand:

```bash
rustup target add aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios aarch64-apple-ios-macabi x86_64-apple-ios-macabi aarch64-apple-darwin x86_64-apple-darwin
```

Rebuild the xcframework whenever `nexpdf.h` changes: `Generated.swift` calls every function of the header, so a copy built from an older core does not link (or compile).

Each Rust target is a release build of its own, which takes time and disk space. For local work two variables narrow the build; the result replaces `sdks/swift/NexPdfCore.xcframework` like a full one, so never ship it:

```bash
# Only the simulator and macOS slices, Apple silicon only (enough for `swift test` and the simulator).
NEXPDF_XCFRAMEWORK_SLICES="simulator macos" NEXPDF_XCFRAMEWORK_ARCHS=arm64 scripts/build-ios-xcframework.sh
```

`NEXPDF_XCFRAMEWORK_SLICES` takes any of `ios`, `simulator`, `catalyst` and `macos` (default: all four); `NEXPDF_XCFRAMEWORK_ARCHS` is `arm64` or `all` (default).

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

`NexPdfDocument` is not thread-safe. Use one document from one queue at a time, or work on a `copy(password:)` (pass the password the document was opened with: saved bytes stay encrypted; `NexPdfDocument.reopen(data:password:)` does the same for saved bytes).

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
- `NexPdfReaderController` drives the reader from the app: `open(data:name:password:)` (also `async`), `documentData()` (prefer the `async` version: the synchronous one waits for queued edits), `finish()`, `setMode(_:)`, `goToPage(_:)` (1-based), `undo()`, `redo()`, `pageCount`, `currentPage`, `mode`, `fileName`.
- Each reader has its own configuration: two readers on screen do not affect each other. The string table is shared by the process; the reader that appeared last sets the language.
- The reader never blocks the main thread on the engine: edits, undo, search and form changes run on the document's queue ahead of page renders, renders of pages scrolled away are dropped, and exports work on a private copy while the reader stays usable. An edit is one undo step: if it fails halfway (several pages, several fields), the whole step is rolled back. Undo history is bounded as on Android (25 steps, at most 192 MB of snapshots on disk): the newest 32 MB stay in memory, older snapshots go to `Library/Caches/NexPdfReader/history` (complete file protection) and are deleted with the reader. A password-protected document keeps its password in memory while open, so undo, OCR and signing work on it. Shared files go in a temporary directory of their own with a safe name and are deleted when the share sheet closes.
- `NexPdfUIEvent` reports `documentLoaded`, `documentChanged`, `modeChanged`, `pageChanged`, `customItemTapped` and `closed`. Its `type` and `data` keys match the web SDK events.
- Forms are filled on the page in the viewer and in Forms mode (no field tool armed): text fields become text fields on tap (alignment, font size and colour from the field, password, max length), check boxes and radio buttons toggle, combo boxes open a menu and list boxes are lists. Tapping an unsigned signature field opens "Add signature" (Draw, Image or Type), whose picture goes into the field with `setSignatureAppearance(name:rgba:width:height:)`, without a digital signature. Read-only fields, push buttons and signed fields are not editable; `readOnly` turns filling off. "Fill fields" in Forms mode remains as a list.
- `NexPdfReaderViewController` is the UIKit wrapper, also built from configuration JSON with `init(document:fileName:configurationJSON:onEvent:onFinish:)`. Presented modally, it shows a close button.
- Edits survive the system ending the app in the background: when the app goes to the background an edited document is written to `Library/Caches/NexPdfReader/state/` (file protection until the first unlock, as it may be written while the device locks; still encrypted when it was opened with a password, and the password is never written), and the reader keeps its name, page and mode in the scene's `@SceneStorage`. When SwiftUI restores the scene, the reader reopens that copy, as edited, instead of the document it was given (asking for the password again if needed). The copy is deleted when the reader is closed with the app in the foreground, and after two days otherwise. UIKit hosts that do not restore their scenes (Flutter, React Native) do not get this, as on Android when the host activity is destroyed; use `onFinish`.
- Getting the edited document back: give the view controller `onFinish` (an init parameter or the property). When it is dismissed (itself or the container it is in) or popped from a navigation controller it calls `onFinish` once, after the `closed` event (being covered by another screen does not count), with a `NexPdfReaderResult`: `fileURL` (the PDF with every change, saved in `Library/Caches/NexPdfReader/results/<UUID>/`; your app owns it, so move or delete it), `data` (reads that file), `modified` (an edit, undo/redo, OCR or a signature happened) and `fileName`; nil when no document was open. Without `onFinish` nothing is saved. With `NexPdfReaderView`, call `await controller.finish()` before you dismiss it.

```swift
let reader = NexPdfReaderViewController(document: pdf, fileName: "form.pdf", configurationJSON: json, onFinish: { result in
    guard let result, result.modified, let url = result.fileURL else { return }
    upload(url)                                   // then delete it
})
present(reader, animated: true)
```

## Licensing

iOS keys are issued for platform `ios` and the app's bundle id. See licensing.

```swift
let xml = try String(contentsOf: Bundle.main.url(forResource: "nexpdf_license", withExtension: "xml")!, encoding: .utf8)
try NexPdf.activateLicense(xml)                        // appId defaults to Bundle.main.bundleIdentifier
if NexPdf.isLicensed("ocr") { … }
```

`activateLicense(_:appId:platform:)` returns 2 (licensed) or 1 (trial) and throws `NexPdfError` otherwise. The platform defaults to `ios` on iOS and `macos` on macOS. `NexPdf.licenseStatus` has `state`, `licensee`, `tier`, `modules`, `days_left` and `watermark`. Without a license, only viewing works and rendered pages carry a watermark.

## Requirements

- iOS 15, Mac Catalyst 15 or macOS 13, Swift 5.9. `NexPdfUI` is iOS (and Mac Catalyst) only.
- `NexPdfCore.xcframework` in `sdks/swift`, built with `scripts/build-ios-xcframework.sh`.
- The iOS demo app links with `OTHER_LDFLAGS = -lc++`.

## Tests and regenerating

`swift test` in `sdks/swift` runs `Tests/NexPdfTests` on macOS. Set `NEXPDF_LICENSE` to the path of a `macos` license file, and optionally `NEXPDF_APP_ID` (default `nexpdf-swift-tests`), to run the licensed round trip.

`Sources/NexPdf/Generated.swift` is generated from `nexpdf.h` by `scripts/gen_swift.py`. Do not edit it by hand.
