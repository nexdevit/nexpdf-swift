import XCTest
@_spi(UI) @testable import NexPdf

/// The reader's document state (`NexPdfDocState`) with the real engine: password-protected
/// documents through undo / redo / private copies (MOB-04) and multi-step edits that fail midway
/// (MOB-12). Edits need a licence: `NEXPDF_LICENSE` (+ `NEXPDF_APP_ID`, `NEXPDF_PLATFORM`), else
/// the repository's internal trial key (macOS) or iOS demo key (simulator); skipped when none
/// activates.
final class ReaderDocStateTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        try Self.license()
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("nexpdf-docstate-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let tmp { try? FileManager.default.removeItem(at: tmp) }
    }

    private static var licensed: Bool?

    private static func license() throws {
        if licensed == nil {
            let env = ProcessInfo.processInfo.environment
            var key = env["NEXPDF_LICENSE"]
            var app = env["NEXPDF_APP_ID"] ?? "nexpdf-swift-tests"
            var platform = env["NEXPDF_PLATFORM"]
            if key == nil {
                // sdks/swift/Tests/NexPdfTests/<this file> -> licensing/: the internal trial key on
                // macOS (platform "server"), the iOS demo key in the simulator.
                let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                #if os(iOS)
                let (file, appId, plat) = ("licensing/ios-demo.key", "com.nexdevit.nexpdf.demo", "ios")
                #else
                let (file, appId, plat) = ("licensing/webviewer-trial.key", "nexpdf-webviewer", "server")
                #endif
                let trial = repo.appendingPathComponent(file)
                if FileManager.default.fileExists(atPath: trial.path) {
                    key = trial.path
                    app = appId
                    platform = plat
                }
            }
            if let key, let text = try? String(contentsOfFile: key, encoding: .utf8) {
                licensed = (try? NexPdf.activateLicense(text, appId: app, platform: platform)) != nil
            } else {
                licensed = false
            }
        }
        if licensed != true { throw XCTSkip("no licence that activates (NEXPDF_LICENSE or licensing/webviewer-trial.key)") }
    }

    /// A two-page PDF; with `password`, AES-256 encrypted with it as the user password.
    private func makePdf(password: String? = nil) throws -> Data {
        let d = try NexPdfDocument.fromHtml(html: "<p>one</p><div style='page-break-before:always'>two</div>")
        if d.pages < 2 { _ = try d.addBlankPage() }
        if let password { _ = try d.encryptAes256(userPw: password, ownerPw: password + "-owner") }
        return try d.saveBytes()
    }

    private func state(_ data: Data, password: String?) throws -> NexPdfDocState {
        let s = NexPdfDocState(history: NexPdfEditHistory(directory: tmp.appendingPathComponent("history")))
        s.password = password
        s.install(try NexPdfDocument.open(data: data, password: password))
        return s
    }

    private func annotationCount(_ d: NexPdfDocument?) throws -> Int {
        let json = try XCTUnwrap(d).annotationsJson(pageIndex: 0)
        return (NexPdf.json(json) as? [Any])?.count ?? -1
    }

    private func note(_ d: NexPdfDocument) throws {
        _ = try d.addAnnotation(pageIndex: 0, kind: "Square", colorHex: "#E5484D", opacity: 1, contents: "x",
                                llx: 72, lly: 72, urx: 144, ury: 144)
    }

    // MARK: MOB-04

    func testEncryptedDocumentUndoRedoAndCopies() throws {
        let pw = "s3cret-pw"
        let data = try makePdf(password: pw)
        // The bytes really need the password.
        XCTAssertThrowsError(try NexPdfDocument.open(data: data))
        let s = try state(data, password: pw)
        XCTAssertEqual(try annotationCount(s.doc), 0)

        guard case .applied = s.apply(note) else { return XCTFail("edit failed") }
        XCTAssertEqual(try annotationCount(s.doc), 1)
        // Saved bytes stay encrypted: snapshots and copies are reopened with the session password.
        XCTAssertThrowsError(try NexPdfDocument.open(data: try XCTUnwrap(s.doc).saveBytes()))

        guard case .done = s.step(back: true) else { return XCTFail("undo failed") }
        XCTAssertEqual(try annotationCount(s.doc), 0)
        XCTAssertTrue(s.undoState.canRedo)
        guard case .done = s.step(back: false) else { return XCTFail("redo failed") }
        XCTAssertEqual(try annotationCount(s.doc), 1)

        // The private copy exports, OCR and signing work on.
        let copy = try XCTUnwrap(s.doc).copy(password: pw)
        XCTAssertEqual(try annotationCount(copy), 1)
        XCTAssertEqual(copy.pages, s.doc?.pages)
        // Without the password the copy cannot be made (what the reader did before).
        XCTAssertThrowsError(try XCTUnwrap(s.doc).copy())
    }

    func testReopenFallsBackForUnencryptedBytes() throws {
        let plain = try makePdf()
        XCTAssertEqual(try NexPdfDocument.reopen(data: plain, password: "unused").pages, 2)
        XCTAssertEqual(try NexPdfDocument.reopen(data: plain, password: nil).pages, 2)
        let locked = try makePdf(password: "right")
        XCTAssertThrowsError(try NexPdfDocument.reopen(data: locked, password: "wrong"))
        XCTAssertEqual(try NexPdfDocument.reopen(data: locked, password: "right").pages, 2)
    }

    // MARK: MOB-12

    func testAMultiStepEditFailingMidwayIsRolledBack() throws {
        struct Midway: Error {}
        let s = try state(try makePdf(), password: nil)
        let before = s.generation
        let out = s.apply { d in
            try self.note(d)          // step 1 changes page 1 ...
            _ = try d.addBlankPage()  // ... step 2 adds a page ...
            throw Midway()            // ... step 3 fails.
        }
        guard case .failed(let e, let restored) = out else { return XCTFail("expected a failure") }
        XCTAssertTrue(e is Midway)
        XCTAssertEqual(restored, s.generation)
        XCTAssertGreaterThan(s.generation, before, "renders of the half-edited document are dropped")
        XCTAssertEqual(s.doc?.pages, 2, "the added page is gone")
        XCTAssertEqual(try annotationCount(s.doc), 0, "the annotation is gone")
        XCTAssertFalse(s.undoState.canUndo, "nothing changed, so there is nothing to undo")
    }

    func testAFailedEditOfAnEncryptedDocumentIsRolledBackToo() throws {
        struct Midway: Error {}
        let s = try state(try makePdf(password: "pw-123456"), password: "pw-123456")
        guard case .failed(_, let restored) = s.apply({ d in try self.note(d); throw Midway() }) else { return XCTFail() }
        XCTAssertNotNil(restored)
        XCTAssertEqual(try annotationCount(s.doc), 0)
    }

    func testEngineErrorsAfterAChangeAreRolledBack() throws {
        let s = try state(try makePdf(), password: nil)
        let out = s.apply { d in
            try self.note(d)
            _ = try d.deletePage(pageIndex: 99) // the engine refuses
        }
        guard case .failed = out else { return XCTFail("expected a failure") }
        XCTAssertEqual(try annotationCount(s.doc), 0)
        XCTAssertFalse(s.undoState.canUndo)
        // A good edit afterwards is one undo step.
        guard case .applied = s.apply(note) else { return XCTFail() }
        XCTAssertTrue(s.undoState.canUndo)
        guard case .done = s.step(back: true) else { return XCTFail() }
        XCTAssertEqual(try annotationCount(s.doc), 0)
    }

    func testUndoOnEmptyHistoryAndWithoutDocument() {
        let s = NexPdfDocState(history: NexPdfEditHistory(directory: tmp.appendingPathComponent("h")))
        guard case .nothing = s.step(back: true) else { return XCTFail() }
        guard case .failed(let e, nil) = s.apply({ _ in }) else { return XCTFail() }
        XCTAssertTrue(e is NexPdfReaderError)
    }
}
