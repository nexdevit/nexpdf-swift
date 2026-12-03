#if os(iOS)
import Foundation
@_spi(UI) import NexPdf
import SwiftUI
import UIKit

enum Mode: String, CaseIterable, Identifiable {
    case viewer, annotations, content, forms, redaction
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .viewer: return "eye"
        case .annotations: return "pencil.tip.crop.circle"
        case .content: return "character.cursor.ibeam"
        case .forms: return "checkmark.square"
        case .redaction: return "rectangle.fill"
        }
    }
}

/// Annotation tools, as on Android (key = core annotation kind).
let ANNOT_TOOLS: [(key: String, icon: String)] = [
    ("Select", "cursorarrow"), ("Note", "text.bubble"), ("Highlight", "highlighter"), ("Underline", "underline"),
    ("Squiggly", "scribble"), ("StrikeOut", "strikethrough"), ("Ink", "pencil.tip"), ("InkHL", "paintbrush.pointed"),
    ("Circle", "circle"), ("Square", "square"), ("Arrow", "arrow.up.right"), ("Line", "line.diagonal"),
    ("Polygon", "hexagon"), ("Cloud", "cloud"), ("FreeText", "textformat"), ("Callout", "text.bubble.fill"),
    ("Stamp", "seal"), ("Signature", "signature"),
]
let FORM_TOOLS: [(key: String, icon: String)] = [
    ("text", "character.textbox"), ("checkbox", "checkmark.square"), ("radio", "smallcircle.filled.circle"),
    ("listbox", "list.bullet.rectangle"), ("combobox", "chevron.down.square"), ("signature", "signature"),
    ("button", "rectangle.and.hand.point.up.left"), ("barcode", "barcode"),
]

struct ToolStyle: Equatable {
    var color: Color
    var opacity: Double
    var width: Double
    var hex: String { color.hexString }
}

func defaultStyle(_ tool: String) -> ToolStyle {
    switch tool {
    case "Highlight": return ToolStyle(color: Color(hex: "#F8C45A"), opacity: 0.5, width: 2)
    case "Underline": return ToolStyle(color: Color(hex: "#5B6CF0"), opacity: 1, width: 2)
    case "StrikeOut": return ToolStyle(color: Color(hex: "#E5372B"), opacity: 1, width: 2)
    case "Squiggly": return ToolStyle(color: Color(hex: "#2FB344"), opacity: 1, width: 2)
    case "InkHL": return ToolStyle(color: Color(hex: "#F8C45A"), opacity: 0.4, width: 10)
    case "Ink": return ToolStyle(color: Color(hex: "#2557D6"), opacity: 1, width: 2.5)
    case "FreeText", "Callout": return ToolStyle(color: Color(hex: "#1F2328"), opacity: 1, width: 2)
    case "Stamp": return ToolStyle(color: Color(hex: "#30A46C"), opacity: 1, width: 2)
    case "Signature": return ToolStyle(color: Color(hex: "#1D1B18"), opacity: 1, width: 2)
    default: return ToolStyle(color: Color(hex: "#E5484D"), opacity: 1, width: 2)
    }
}

/// A box in PDF space (origin bottom-left), with optional payload.
struct PdfBox: Identifiable, Equatable {
    var id = UUID()
    var rect: CGRect // x = llx, y = lly, width, height
    var text = ""
    var key = "" // content id / annotation "num:gen"
    var kind = ""
    var size: Double = 12
    var color = "#1F2328"
    var family = "Helvetica"
    var bold = false
    var italic = false
    var isImage: Bool { kind == "image" }
}

/// How a page is shown (`nexpdf_page_view_json`): crop box, /Rotate, /UserUnit. `toDisplay` maps
/// PDF user space to display points (origin top-left of the rotated page, y down). Every
/// screen <-> PDF conversion in the UI goes through it (times `k` view units per point) or its
/// inverse, so rotated pages and crop boxes that don't start at 0,0 line up.
struct PageGeometry: Equatable {
    var size: CGSize
    var rotation = 0
    var userUnit = 1.0
    var crop: CGRect
    var toDisplay: CGAffineTransform

    /// Unrotated page of `size` whose crop box starts at 0,0 (fallback).
    init(size: CGSize) {
        self.size = size
        crop = CGRect(origin: .zero, size: size)
        toDisplay = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height)
    }

    init?(json: String) {
        guard let o = NexPdf.json(json) as? [String: Any],
              let w = (o["width"] as? NSNumber)?.doubleValue, let h = (o["height"] as? NSNumber)?.doubleValue,
              let m = (o["to_display"] as? [NSNumber])?.map(\.doubleValue), m.count == 6 else { return nil }
        size = CGSize(width: w, height: h)
        rotation = (o["rotation"] as? NSNumber)?.intValue ?? 0
        userUnit = (o["user_unit"] as? NSNumber)?.doubleValue ?? 1
        let c = (o["crop"] as? [NSNumber])?.map(\.doubleValue) ?? [0, 0, w, h]
        crop = c.count == 4 ? CGRect(x: c[0], y: c[1], width: c[2] - c[0], height: c[3] - c[1]) : CGRect(origin: .zero, size: size)
        toDisplay = CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5])
    }

    /// PDF -> view at `k` view units per display point.
    func viewTransform(_ k: CGFloat) -> CGAffineTransform { toDisplay.concatenating(CGAffineTransform(scaleX: k, y: k)) }
    func toView(_ p: CGPoint, _ k: CGFloat = 1) -> CGPoint { p.applying(viewTransform(k)) }
    func toPdf(_ p: CGPoint, _ k: CGFloat = 1) -> CGPoint { p.applying(viewTransform(k).inverted()) }
    /// PDF rect -> view rect (bounding box of the mapped corners).
    func rectToView(_ r: CGRect, _ k: CGFloat = 1) -> CGRect { r.applying(viewTransform(k)) }
    /// View rect -> PDF rect (x = llx, y = lly).
    func rectToPdf(_ r: CGRect, _ k: CGFloat = 1) -> CGRect { r.standardized.applying(viewTransform(k).inverted()) }
    /// A view-space displacement as a PDF-space displacement.
    func deltaToPdf(_ dx: CGFloat, _ dy: CGFloat, _ k: CGFloat = 1) -> CGPoint {
        let t = viewTransform(k).inverted()
        return CGPoint(x: t.a * dx + t.c * dy, y: t.b * dx + t.d * dy)
    }
}

/// One widget (a field's box on a page) from `nexpdf_form_fields_json`.
struct FormWidget: Equatable, Identifiable {
    var num: Int
    var gen: Int
    var page: Int
    var rect: CGRect // PDF space: x = llx, y = lly
    var onState: String?
    var id: String { "\(num):\(gen)" }
}

struct FormOption: Equatable, Hashable {
    var value: String
    var text: String
}

/// An AcroForm field as `nexpdf_form_fields_json` reports it.
struct FormField: Equatable, Identifiable {
    var name: String
    var kind: String // text, checkbox, radio, choice, button, signature
    /// Text value, radio state or the first selected option.
    var value = ""
    /// Selected options of a choice field.
    var selected: [String] = []
    var checked = false
    var readOnly = false
    var required = false
    var widgets: [FormWidget] = []
    var combo = false
    var editable = false
    var multiSelect = false
    var options: [FormOption] = []
    var align = "left"
    /// nil = auto size.
    var fontSize: Double?
    var textColor: String?
    var multiline = false
    var password = false
    var comb = false
    var maxLen: Int?
    var signed = false
    var hasAppearance = false
    var id: String { name }

    init?(json o: [String: Any]) {
        guard let name = o["name"] as? String, let kind = o["kind"] as? String else { return nil }
        self.name = name
        self.kind = kind
        switch o["value"] {
        case let b as Bool: checked = b; value = b ? "true" : "false"
        case let s as String: value = s; selected = [s]
        case let a as [Any]: selected = a.compactMap { $0 as? String }; value = selected.first ?? ""
        default: break
        }
        readOnly = o["read_only"] as? Bool ?? false
        required = o["required"] as? Bool ?? false
        let num = { (v: Any?) in (v as? NSNumber)?.doubleValue }
        widgets = (o["widgets"] as? [[String: Any]] ?? []).compactMap { w in
            guard let n = (w["num"] as? NSNumber)?.intValue, let page = (w["page"] as? NSNumber)?.intValue,
                  let llx = num(w["llx"]), let lly = num(w["lly"]), let urx = num(w["urx"]), let ury = num(w["ury"]) else { return nil }
            return FormWidget(num: n, gen: (w["gen"] as? NSNumber)?.intValue ?? 0, page: page,
                              rect: CGRect(x: min(llx, urx), y: min(lly, ury), width: abs(urx - llx), height: abs(ury - lly)),
                              onState: w["on_state"] as? String)
        }
        combo = o["combo"] as? Bool ?? false
        editable = o["editable"] as? Bool ?? false
        multiSelect = o["multi_select"] as? Bool ?? false
        options = (o["options"] as? [[String: Any]] ?? []).compactMap { op in
            guard let v = op["value"] as? String else { return nil }
            return FormOption(value: v, text: (op["text"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? v)
        }
        align = o["align"] as? String ?? "left"
        fontSize = num(o["font_size"]).flatMap { $0 > 0 ? $0 : nil }
        textColor = o["text_color"] as? String
        multiline = o["multiline"] as? Bool ?? false
        password = o["password"] as? Bool ?? false
        comb = o["comb"] as? Bool ?? false
        maxLen = (o["max_len"] as? NSNumber)?.intValue
        signed = o["signed"] as? Bool ?? false
        hasAppearance = o["has_appearance"] as? Bool ?? false
    }

    /// Whether the in-place editor lets the user change it.
    var isFillable: Bool { !readOnly && kind != "button" && !(kind == "signature" && signed) }

    /// Whether a radio / check box widget is on.
    func isOn(_ w: FormWidget) -> Bool {
        kind == "radio" ? (w.onState != nil && w.onState == value) : checked
    }
}

/// A widget with its field (what the page overlay draws).
struct FormWidgetRef: Identifiable {
    var field: FormField
    var widget: FormWidget
    var id: String { widget.id }
}

/// A saved hand-drawn signature: normalised strokes (0…1) as on Android: {c, a, w, s}.
struct SavedSignature: Codable, Identifiable, Equatable {
    var id = UUID()
    var c: String
    var a: Double
    var w: Double
    var s: [[Double]]
}

/// An error of the reader itself (not of the engine).
typealias ReaderError = NexPdfReaderError

/// A file handed to the share sheet, in its own directory (removed when the sheet closes).
struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
    let dir: URL
}

/// Temporary files of one reader: the undo snapshots spilled to disk (caches directory), the
/// files handed to the share sheet (temporary directory), each in a directory of its own, and the
/// recovery copy of an edited document written when the app goes to the background (complete
/// file protection; the recovery copy until the first unlock, as the device may be locking while
/// it is written). Snapshots and shares are deleted when the reader goes away; whatever
/// an earlier run left (a crash, a kill) is deleted when the first reader of a process starts.
/// Recovery copies outlive the process (that is their point) and are deleted when the reader is
/// closed in the foreground, or after two days (as on Android).
final class ReaderFiles: @unchecked Sendable {
    static let root = FileManager.default.temporaryDirectory.appendingPathComponent("NexPdfReader", isDirectory: true)
    static let cachesRoot = (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        ?? FileManager.default.temporaryDirectory).appendingPathComponent("NexPdfReader", isDirectory: true)
    static let historyRoot = cachesRoot.appendingPathComponent("history", isDirectory: true)
    static let stateRoot = cachesRoot.appendingPathComponent("state", isDirectory: true)
    static let shareRoot = root.appendingPathComponent("share", isDirectory: true)
    /// How long a recovery copy nobody came back for is kept.
    static let stateLifetime: TimeInterval = 2 * 24 * 3600
    /// Runs once per process, before the first reader creates anything.
    private static let sweep: Void = {
        NexPdfSafeFile.sweep(historyRoot, keeping: [])
        NexPdfSafeFile.sweep(shareRoot, keeping: [])
        NexPdfSafeFile.sweep(stateRoot, olderThan: Date().addingTimeInterval(-stateLifetime))
    }()

    let id = UUID().uuidString
    private let lock = NSLock()
    private var shares: Set<URL> = []
    private var _recoveryId: String

    init() {
        _ = Self.sweep
        _recoveryId = id
    }

    deinit {
        removeAllShares()
        try? FileManager.default.removeItem(at: historyDir)
    }

    var historyDir: URL { Self.historyRoot.appendingPathComponent(id, isDirectory: true) }

    /// The name of this reader's recovery copy: its own id, or the one it was restored from.
    var recoveryId: String {
        get { lock.lock(); defer { lock.unlock() }; return _recoveryId }
        set { lock.lock(); _recoveryId = newValue; lock.unlock() }
    }

    /// The recovery copy named `id` (nil for a name that is not one of ours).
    static func recoveryURL(_ id: String) -> URL? {
        guard UUID(uuidString: id) != nil else { return nil }
        return stateRoot.appendingPathComponent(id + ".pdf", isDirectory: false)
    }

    func writeRecovery(_ data: Data) -> Bool {
        guard let url = Self.recoveryURL(recoveryId) else { return false }
        do {
            try NexPdfSafeFile.makeDirectory(Self.stateRoot)
            // Written on the way to the background: the device may be locking.
            try data.write(to: url, options: NexPdfSafeFile.backgroundWrite)
            return true
        } catch {
            return false
        }
    }

    func removeRecovery() {
        if let url = Self.recoveryURL(recoveryId) { try? FileManager.default.removeItem(at: url) }
    }

    /// A new directory for one share.
    func newShareDir() throws -> URL {
        let dir = try NexPdfSafeFile.makeUniqueDirectory(in: Self.shareRoot.appendingPathComponent(id, isDirectory: true))
        lock.lock()
        shares.insert(dir)
        lock.unlock()
        return dir
    }

    func removeShareDir(_ dir: URL) {
        lock.lock()
        let known = shares.remove(dir) != nil
        lock.unlock()
        if known { try? FileManager.default.removeItem(at: dir) }
    }

    func removeAllShares() {
        lock.lock()
        shares.removeAll()
        lock.unlock()
        try? FileManager.default.removeItem(at: Self.shareRoot.appendingPathComponent(id, isDirectory: true))
    }
}

/// What the document queue owns (see `NexPdfDocState`). Only touched inside jobs of
/// `DocModel.worker`, one at a time.
typealias DocState = NexPdfDocState

/// One document, its edit history and what the UI shows. Every engine call runs on `worker`
/// (NexPDF documents allow one thread at a time), never on the main thread: edits, undo, search
/// and form reloads are interactive jobs that go ahead of queued page renders, renders are
/// dropped at dequeue once stale, and long jobs (exports, OCR, signing) run on a private copy.
@MainActor
final class DocModel: ObservableObject {
    let ui: NexUI
    private let worker = NexPdfWorkQueue(label: "com.nexdevit.nexpdf.reader.doc")
    private let state: DocState
    private let files: ReaderFiles
    /// Mirror of `state.generation` as far as the UI has caught up.
    private var generation = 0
    /// Cancelled (and replaced) when the pages view goes away: every queued render is dropped.
    private var renderEpoch = NexPdfTicket()
    private var searchToken = 0
    private var busyToken = 0
    /// Fields with a change on its way to the engine (a second tap waits for the first).
    private var pendingFields: Set<String> = []

    private(set) var hasDocument = false
    /// Set by edits; reported (with the bytes) when the reader closes.
    private(set) var modified = false
    /// Bumped by every change; the recovery copy on disk is of `recoveryVersion`.
    private var editVersion = 0
    private var recoveryVersion = 0

    @Published var name = "NexPDF.pdf"
    /// Displayed page sizes in points (crop box, rotation and user unit applied).
    @Published var pageSizes: [CGSize] = []
    /// Per-page display geometry; convert through it, never through `pageSizes` alone.
    @Published var pageGeometry: [PageGeometry] = []
    @Published var pageVersions: [Int] = []
    @Published var currentPage = 0 {
        didSet { if oldValue != currentPage && hasDocument { ui.emit(.pageChanged, ["page": currentPage + 1, "pageCount": pageCount]) } }
    }
    @Published var mode: Mode = .viewer {
        didSet { if oldValue != mode { resetTools(); ui.emit(.modeChanged, ["mode": mode.rawValue]) } }
    }
    @Published var annotTool: String?
    @Published var formTool: String?
    @Published var contentTool: String? // "edit" / "add"
    @Published var redactArmed = false
    @Published var redactWhite = false
    @Published var measureKind: String?
    @Published var styles: [String: ToolStyle] = [:] {
        didSet {
            guard !loadingStyles else { return }
            for (k, v) in styles where oldValue[k] != v { ui.remember(k, v) }
        }
    }
    /// True while the initial styles are filled in, so they are not saved as user choices.
    private var loadingStyles = false
    @Published var canUndo = false
    @Published var canRedo = false
    @Published var toast: String?
    @Published var night = UserDefaults.standard.bool(forKey: "night")
    @Published var searchHits: [(page: Int, box: PdfBox)] = []
    @Published var hitIndex = -1
    @Published var selectedAnnot: (page: Int, box: PdfBox)?
    @Published var contentBlocks: [Int: [PdfBox]] = [:]
    @Published var annotBoxes: [Int: [PdfBox]] = [:]
    @Published var pendingSignature: SavedSignature?
    /// A long job's label. `busyBlocking`: a modal overlay (the job replaces the document);
    /// otherwise a small badge and the reader stays usable (exports work on a private copy).
    @Published var busy: String?
    @Published var busyBlocking = true
    @Published var protected = false
    /// Stamp text chosen from annotationsConfig.stamps.
    @Published var stampLabel: String?
    /// The AcroForm fields (`nexpdf_form_fields_json`), reloaded after every change.
    @Published var formFields: [FormField] = []
    /// Set by the page overlay when an unsigned signature field is tapped (field name).
    @Published var signatureRequest: String?
    /// A file ready for the share sheet.
    @Published var shareItem: ShareItem?

    /// The file exactly as opened: signatures are verified over the original bytes.
    private(set) var openedBytes = Data()
    var renderCache = NSCache<NSString, UIImage>()

    init(ui: NexUI) {
        self.ui = ui
        let files = ReaderFiles()
        self.files = files
        state = DocState(history: NexPdfEditHistory(directory: files.historyDir))
        applyConfig()
        // An edited document is written to disk when the app goes to the background, so the
        // edits survive the system ending the process (restored by `ContentView`).
        backgroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                                    object: nil, queue: .main) { [weak self] _ in
            let app = UIApplication.shared
            var task = UIBackgroundTaskIdentifier.invalid
            task = app.beginBackgroundTask(withName: "NexPdfReader.recovery") {
                app.endBackgroundTask(task)
                task = .invalid
            }
            Task { @MainActor in
                await self?.saveRecovery()
                if task != .invalid { app.endBackgroundTask(task) }
            }
        }
    }

    deinit {
        if let backgroundObserver { NotificationCenter.default.removeObserver(backgroundObserver) }
        // Closed by the user (app in the foreground): the recovery copy is not needed any more.
        // Torn down in the background (the system discarding the scene) it is what brings the
        // edits back; it is deleted after `ReaderFiles.stateLifetime` if nobody does.
        let files = self.files
        DispatchQueue.main.async {
            if UIApplication.shared.applicationState != .background { files.removeRecovery() }
        }
    }

    private var backgroundObserver: NSObjectProtocol?

    private func markModified() {
        modified = true
        editVersion += 1
    }

    // MARK: recovery

    /// What the scene keeps to bring an edited document back after the process was ended.
    struct Recovery: Codable, Equatable {
        var id: String
        var name: String
        var page: Int
        var mode: String

        init(id: String, name: String, page: Int, mode: String) {
            self.id = id; self.name = name; self.page = page; self.mode = mode
        }

        init?(_ json: String) {
            guard !json.isEmpty, let r = try? JSONDecoder().decode(Recovery.self, from: Data(json.utf8)) else { return nil }
            self = r
        }

        var json: String { (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "" }
    }

    /// The scene storage value for the current state: empty when there is nothing to recover.
    var recoveryInfo: String {
        guard hasDocument, modified else { return "" }
        return Recovery(id: files.recoveryId, name: name, page: currentPage, mode: mode.rawValue).json
    }

    /// Writes the edited document to its recovery file (nothing to do when it is unchanged
    /// since the last write; an unmodified document has none).
    func saveRecovery() async {
        guard hasDocument else { return }
        guard modified else {
            files.removeRecovery()
            return
        }
        let version = editVersion
        guard version != recoveryVersion, let data = await bytes() else { return }
        let files = self.files
        if await Self.offMain({ files.writeRecovery(data) }) { recoveryVersion = version }
    }

    /// The recovery copy `r` names, if it is still there.
    nonisolated static func recoveryData(_ r: Recovery) async -> Data? {
        guard let url = ReaderFiles.recoveryURL(r.id) else { return nil }
        return await offMain { try? Data(contentsOf: url) }
    }

    /// Tool styles and night mode from the UI configuration.
    func applyConfig() {
        loadingStyles = true
        for (k, _) in ANNOT_TOOLS where k != "Select" { styles[k] = ui.initialStyle(k) }
        loadingStyles = false
        if let n = ui.config.readerConfig?.nightMode { night = n }
        if hasDocument && !ui.modes.contains(mode) { mode = ui.initialMode }
    }

    var docInfo: [String: Any] { ["filename": name, "pageCount": pageCount, "canUndo": canUndo, "canRedo": canRedo] }

    var pageCount: Int { pageSizes.count }

    // MARK: document access

    /// Runs `work` with the current document on the document queue (ahead of queued renders).
    func read<T>(_ work: @escaping (NexPdfDocument) throws -> T) async throws -> T {
        try await worker.perform { [state] in
            guard let d = state.doc else { throw ReaderError.noDocument }
            return try work(d)
        }
    }

    /// `read`, with the result delivered on the main thread.
    func read<T>(_ work: @escaping (NexPdfDocument) throws -> T, done: @escaping (Result<T, Error>) -> Void) {
        Task {
            do { done(.success(try await read(work))) } catch { done(.failure(error)) }
        }
    }

    /// The current PDF with every change applied.
    func bytes() async -> Data? { try? await read { try $0.saveBytes() } }

    /// Blocks until the bytes are ready (only for the synchronous public API).
    func bytesBlocking() -> Data? {
        try? worker.performSync { [state] in try state.doc?.saveBytes() } ?? nil
    }

    /// Runs `work` on a global queue.
    nonisolated static func offMain<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async { cont.resume(returning: work()) }
        }
    }

    // MARK: opening

    /// Opens a PDF (or Word / Excel / PowerPoint, converted). Throws `NexPdfError`; a password
    /// error is reported as `.passwordNeeded`.
    enum OpenError: Error { case passwordNeeded, failed(String) }

    /// Parses a file (any thread).
    nonisolated static func openDocument(data: Data, password: String?) throws -> NexPdfDocument {
        do {
            return try NexPdfDocument.open(data: data, password: password)
        } catch let e as NexPdfError {
            let m = e.message.lowercased()
            if m.contains("password") || m.contains("encrypt") { throw OpenError.passwordNeeded }
            throw OpenError.failed(e.message)
        }
    }

    /// `restored`: the document is a recovery copy (already modified, written under that id).
    func open(data: Data, name: String, password: String? = nil, restored: Recovery? = nil) async throws {
        let r = await Self.offMain { Result { try Self.openDocument(data: data, password: password) } }
        await adopt(try r.get(), data: data, name: name, password: password, restored: restored)
    }

    /// Shows an opened document; forgets the previous one and its history.
    func adopt(_ d: NexPdfDocument, data: Data, name: String, password: String?, restored: Recovery? = nil) async {
        let office = data.starts(with: [0x50, 0x4B, 0x03, 0x04])
        // Pictures (JPEG, PNG, TIFF) are converted too: keep a .pdf name and no original bytes.
        let picture = data.starts(with: [0xFF, 0xD8, 0xFF]) || data.starts(with: [0x89, 0x50, 0x4E, 0x47])
            || data.starts(with: [0x49, 0x49, 0x2A, 0x00]) || data.starts(with: [0x4D, 0x4D, 0x00, 0x2A])
        let converted = office || picture
        let info = await worker.run { [state] () -> (Int, Data, Bool) in
            state.history.removeAll()
            state.password = password
            state.install(d)
            let original = converted ? ((try? d.saveBytes()) ?? Data()) : data
            let encrypted = ((try? d.securityJson()) ?? "").contains("\"encrypted\":true")
            return (state.generation, original, encrypted)
        }
        generation = info.0
        hasDocument = true
        if let restored {
            // Keep writing to the same recovery file; it already holds this state.
            files.recoveryId = restored.id
            markModified()
            recoveryVersion = editVersion
        } else {
            // A different document: the previous one's recovery copy is not wanted any more.
            if modified { files.removeRecovery() }
            modified = false
        }
        self.name = converted ? (name as NSString).deletingPathExtension + ".pdf" : name
        openedBytes = info.1
        protected = info.2
        canUndo = false
        canRedo = false
        selectedAnnot = nil
        searchHits = []
        hitIndex = -1
        currentPage = 0
        await reloadGeometry()
        mode = restored.flatMap { Mode(rawValue: $0.mode) }.flatMap { ui.modes.contains($0) ? $0 : nil } ?? ui.initialMode
        if let page = restored?.page, page > 0, page < pageCount {
            currentPage = page
            scrollRequest = page
        }
        ui.emit(.documentLoaded, docInfo)
        if office { flash(t("office_converted")) }
    }

    /// Display geometry of `page` (a US Letter fallback while nothing is loaded).
    func geometry(_ page: Int) -> PageGeometry {
        pageGeometry[safe: page] ?? PageGeometry(size: pageSizes[safe: page] ?? CGSize(width: 612, height: 792))
    }

    func reloadGeometry() async {
        guard hasDocument else { pageSizes = []; pageGeometry = []; return }
        let r = await worker.run { [state] () -> (Int, [PageGeometry], String?, Bool)? in
            guard let d = state.doc else { return nil }
            let geo = (0..<d.pages).map { i in
                (try? d.pageViewJson(pageIndex: i)).flatMap(PageGeometry.init(json:)) ?? PageGeometry(size: d.pageSize(i))
            }
            // Undoing "Remove password" brings the encryption back.
            let encrypted = ((try? d.securityJson()) ?? "").contains("\"encrypted\":true")
            return (state.generation, geo, try? d.formFieldsJson(), encrypted)
        }
        guard let r, r.0 >= generation else { return }
        generation = r.0
        protected = r.3
        let sizes = r.1.map(\.size)
        pageGeometry = r.1
        pageSizes = sizes
        pageVersions = Array(repeating: (pageVersions.max() ?? 0) + 1, count: sizes.count)
        currentPage = min(currentPage, max(0, sizes.count - 1))
        renderCache.removeAllObjects()
        applyFormFields(r.2)
        await loadOverlays(nil)
    }

    // MARK: editing

    /// Runs an edit as one undoable step (`page` nil = every page changed, or the page list did)
    /// and refreshes what the UI shows, whether it worked or not.
    @discardableResult
    func edit(page: Int?, _ op: @escaping (NexPdfDocument) throws -> Void) async -> Bool {
        guard hasDocument else { return false }
        let (out, undo) = await worker.run { [state] in (state.apply(op), state.undoState) }
        canUndo = undo.canUndo
        canRedo = undo.canRedo
        switch out {
        case .applied(let gen, let count):
            generation = max(generation, gen)
            markModified()
            await changed(page: page, count: count)
            return true
        case .failed(let e, let restored):
            report(e)
            if let g = restored {
                // Earlier steps were rolled back with the document: show it again everywhere.
                generation = max(generation, g)
                selectedAnnot = nil
                await reloadGeometry()
            } else {
                // A rejected value (validation script, read-only): show the stored one again.
                await reloadFormFields()
                await loadOverlays(page)
                if let page, page < pageVersions.count { pageVersions[page] += 1 }
            }
            return false
        }
    }

    /// `edit` for button actions: `done` gets whether it worked, on the main thread.
    func mutate(page: Int?, _ op: @escaping (NexPdfDocument) throws -> Void, then done: ((Bool) -> Void)? = nil) {
        Task {
            let ok = await edit(page: page, op)
            done?(ok)
        }
    }

    func report(_ e: Error) {
        if let e = e as? NexPdfError {
            flash(e.isLicense ? t("license_required") : e.message)
        } else {
            flash(t("action_failed"))
        }
    }

    private func changed(page: Int?, count: Int) async {
        if let page, count == pageSizes.count {
            if page < pageVersions.count { pageVersions[page] += 1 }
            await reloadFormFields()
            await loadOverlays(page)
        } else {
            await reloadGeometry()
        }
        ui.emit(.documentChanged, docInfo)
    }

    /// Forgets the snapshot of an edit that turned out to change nothing.
    func dropLastUndo() {
        Task {
            let undo = await worker.run { [state] () -> (canUndo: Bool, canRedo: Bool) in
                state.history.dropLastUndo()
                return state.undoState
            }
            canUndo = undo.canUndo
            canRedo = undo.canRedo
        }
    }

    func undo() { step(back: true) }
    func redo() { step(back: false) }

    /// Moves one snapshot between the undo and redo stacks and restores it.
    private func step(back: Bool) {
        guard hasDocument else { flash(t("nothing")); return }
        Task {
            let (out, undo) = await worker.run { [state] in (state.step(back: back), state.undoState) }
            canUndo = undo.canUndo
            canRedo = undo.canRedo
            switch out {
            case .nothing:
                flash(t("nothing"))
            case .failed(let e):
                report(e)
            case .done(let gen):
                generation = max(generation, gen)
                markModified()
                selectedAnnot = nil
                await reloadGeometry()
                ui.emit(.documentChanged, docInfo)
            }
        }
    }

    /// Replaces the document (OCR result, signed copy), the current one going to undo.
    func replaceDocument(_ d: NexPdfDocument, pushUndo: Bool) async {
        let (gen, undo) = await worker.run { [state] () -> (Int, (canUndo: Bool, canRedo: Bool)) in
            if pushUndo, let now = try? state.doc?.saveBytes() { state.history.pushUndo(now) }
            state.install(d)
            return (state.generation, state.undoState)
        }
        generation = max(generation, gen)
        markModified()
        canUndo = undo.canUndo
        canRedo = undo.canRedo
        selectedAnnot = nil
        await reloadGeometry()
        ui.emit(.documentChanged, docInfo)
    }

    /// `replaceDocument` with saved bytes (opened with the session password).
    func replaceDocument(data: Data, pushUndo: Bool) async -> Bool {
        let opened = await worker.run { [state] in Result { try state.reopen(data) } }
        switch opened {
        case .success(let d):
            await replaceDocument(d, pushUndo: pushUndo)
            return true
        case .failure(let e):
            report(e)
            return false
        }
    }

    // MARK: tools

    func resetTools() {
        annotTool = mode == .annotations ? "Select" : nil
        formTool = nil
        contentTool = mode == .content ? "edit" : nil
        redactArmed = mode == .redaction
        measureKind = nil
        selectedAnnot = nil
        refreshOverlays()
    }

    var interactive: Bool {
        (mode == .annotations && annotTool != nil && annotTool != "Select")
            || (mode == .forms && formTool != nil)
            || (mode == .content && contentTool == "add")
            || (mode == .redaction && redactArmed)
            || measureKind != nil
    }

    var inkMode: Bool { measureKind == nil && mode == .annotations && (annotTool == "Ink" || annotTool == "InkHL") }
    var lineMode: Bool { measureKind == "distance" || (mode == .annotations && (annotTool == "Line" || annotTool == "Arrow")) }

    // MARK: overlays

    /// Reloads the editable text blocks / annotation boxes the current tool shows.
    func refreshOverlays(page: Int? = nil) {
        Task { await loadOverlays(page) }
    }

    func loadOverlays(_ page: Int?) async {
        guard hasDocument else { return }
        let pages = page.map { [$0] } ?? Array(0..<pageSizes.count)
        let wantContent = mode == .content && contentTool == "edit"
        let wantAnnots = mode == .annotations && annotTool == "Select"
        if !wantContent && page == nil { contentBlocks = [:] }
        if !wantAnnots && page == nil { annotBoxes = [:] }
        guard wantContent || wantAnnots else { return }
        let r = await worker.run { [state] () -> (Int, [Int: String], [Int: String]) in
            var c: [Int: String] = [:], a: [Int: String] = [:]
            if let d = state.doc {
                for p in pages where p < d.pages {
                    if wantContent { c[p] = try? d.pageContentJson(page: p) }
                    if wantAnnots { a[p] = try? d.annotationsJson(pageIndex: p) }
                }
            }
            return (state.generation, c, a)
        }
        guard r.0 == generation else { return }
        // The tool may have changed while this ran.
        if wantContent && mode == .content && contentTool == "edit" {
            for p in pages { contentBlocks[p] = Self.parseContent(r.1[p]) }
        }
        if wantAnnots && mode == .annotations && annotTool == "Select" {
            for p in pages { annotBoxes[p] = Self.parseAnnots(r.2[p]) }
        }
    }

    private static func parseContent(_ s: String?) -> [PdfBox] {
        guard let s, let arr = NexPdf.json(s) as? [[String: Any]] else { return [] }
        return arr.compactMap { o in
            guard let r = o["rect"] as? [Double], r.count == 4, let id = o["id"] as? String else { return nil }
            var b = PdfBox(rect: CGRect(x: r[0], y: r[1], width: r[2] - r[0], height: r[3] - r[1]))
            b.key = id
            b.text = o["text"] as? String ?? ""
            b.kind = o["kind"] as? String ?? "text"
            b.size = o["size"] as? Double ?? 12
            b.color = o["color"] as? String ?? "#1F2328"
            b.family = o["family"] as? String ?? "Helvetica"
            b.bold = o["bold"] as? Bool ?? false
            b.italic = o["italic"] as? Bool ?? false
            return b
        }
    }

    private static func parseAnnots(_ s: String?) -> [PdfBox] {
        guard let s, let arr = NexPdf.json(s) as? [[String: Any]] else { return [] }
        return arr.compactMap { o in
            guard let llx = o["llx"] as? Double, let lly = o["lly"] as? Double, let urx = o["urx"] as? Double, let ury = o["ury"] as? Double,
                  let num = o["num"] as? Int, let gen = o["gen"] as? Int else { return nil }
            var b = PdfBox(rect: CGRect(x: llx, y: lly, width: urx - llx, height: ury - lly))
            b.key = "\(num):\(gen)"
            b.kind = o["kind"] as? String ?? ""
            b.text = o["contents"] as? String ?? ""
            b.color = o["color"] as? String ?? "#E5484D"
            return b
        }
    }

    // MARK: forms on the page

    func reloadFormFields() async {
        let r = await worker.run { [state] () -> (Int, String?) in (state.generation, state.doc.flatMap { try? $0.formFieldsJson() }) }
        guard r.0 == generation else { return }
        applyFormFields(r.1)
    }

    private func applyFormFields(_ s: String?) {
        guard let s, let arr = NexPdf.json(s) as? [[String: Any]] else {
            if !formFields.isEmpty { formFields = [] }
            return
        }
        let fields = arr.compactMap(FormField.init(json:))
        if fields != formFields { formFields = fields }
    }

    /// Fields are filled on the page in the viewer, and in Forms mode while no field tool is armed.
    var formFillingEnabled: Bool {
        hasDocument && !ui.readOnly && (mode == .viewer || (mode == .forms && formTool == nil))
    }

    /// The widgets on `page` the overlay shows: all but push buttons, read-only fields and signed
    /// signature fields.
    func formWidgets(on page: Int) -> [FormWidgetRef] {
        formFields.flatMap { f in
            f.isFillable
                ? f.widgets.filter { $0.page == page && $0.rect.width > 0 && $0.rect.height > 0 }.map { FormWidgetRef(field: f, widget: $0) }
                : []
        }
    }

    /// Sets a field's value (`nexpdf_fill_form_field` runs its scripts and the form's
    /// calculations), with undo, then re-renders every page that shows a field.
    func fillField(_ f: FormField, value: String) {
        formEdit(f) { d in _ = try d.fillFormField(name: f.name, value: value) }
    }

    /// Selects several options of a multi-select list box (through `nexpdf_import_form_json`).
    func fillField(_ f: FormField, values: [String]) {
        guard let data = try? JSONSerialization.data(withJSONObject: [f.name: values]) else { return }
        let json = String(decoding: data, as: UTF8.self)
        formEdit(f) { d in
            _ = try d.importFormJson(json: json)
            _ = try? d.recalculateForms()
        }
    }

    /// Shows a picture (RGBA pixels) in a signature field without signing it digitally.
    func setSignatureAppearance(_ f: FormField, rgba: Data, width: Int, height: Int, then done: ((Bool) -> Void)? = nil) {
        formEdit(f, done) { d in _ = try d.setSignatureAppearance(name: f.name, rgba: rgba, width: UInt32(width), height: UInt32(height)) }
    }

    private func formEdit(_ f: FormField, _ done: ((Bool) -> Void)? = nil, _ op: @escaping (NexPdfDocument) throws -> Void) {
        // A second tap on the same field before the first change is shown would act on a stale value.
        guard !pendingFields.contains(f.name) else { return }
        pendingFields.insert(f.name)
        Task {
            let first = f.widgets.first?.page
            let before = formFields
            let ok = await edit(page: first, op)
            if ok {
                // Calculated fields may sit on other pages: re-render every page that shows a field.
                let pages = Set((before + formFields).flatMap { $0.widgets.map(\.page) })
                for p in pages where p != first && p < pageVersions.count { pageVersions[p] += 1 }
            }
            pendingFields.remove(f.name)
            done?(ok)
        }
    }

    // MARK: search

    func search(_ q: String) {
        searchToken += 1
        let token = searchToken
        guard hasDocument, !q.trimmingCharacters(in: .whitespaces).isEmpty else { searchHits = []; hitIndex = -1; return }
        Task {
            let s = (try? await read { try $0.searchJson(query: q) }) ?? "[]"
            guard token == searchToken else { return }
            let arr = NexPdf.json(s) as? [[String: Any]] ?? []
            searchHits = arr.compactMap { o in
                guard let p = o["page"] as? Int, let llx = o["llx"] as? Double, let lly = o["lly"] as? Double,
                      let urx = o["urx"] as? Double, let ury = o["ury"] as? Double else { return nil }
                return (p, PdfBox(rect: CGRect(x: llx, y: lly, width: urx - llx, height: ury - lly), text: o["context"] as? String ?? ""))
            }
            hitIndex = searchHits.isEmpty ? -1 : 0
            if let first = searchHits.first { currentPage = first.page; scrollRequest = first.page }
            if searchHits.isEmpty { flash(t("no_results")) }
        }
    }

    func stepHit(_ delta: Int) {
        guard !searchHits.isEmpty else { return }
        hitIndex = (hitIndex + delta + searchHits.count) % searchHits.count
        scrollRequest = searchHits[hitIndex].page
    }

    /// Set to a page index to make the page view scroll there.
    @Published var scrollRequest: Int?

    // MARK: rendering

    func renderKey(_ page: Int, _ px: Int) -> NSString { "\(page)-\(pageVersions[safe: page] ?? 0)-\(px)" as NSString }

    /// Renders a page in the background lane. Returns the ticket that cancels it (nil when the
    /// image came from the cache). A render is dropped when it reaches the front of the queue
    /// if its ticket was cancelled, the document was replaced or the pages view went away.
    @discardableResult
    func render(page: Int, widthPx: Int, done: @escaping (UIImage?) -> Void) -> NexPdfTicket? {
        guard hasDocument, page < pageSizes.count else { done(nil); return nil }
        let key = renderKey(page, widthPx)
        if let img = renderCache.object(forKey: key) { done(img); return nil }
        let dpi = max(48, min(300, Double(widthPx) * 72 / max(1, pageSizes[page].width)))
        let ticket = NexPdfTicket(), epoch = renderEpoch, gen = generation
        worker.enqueue(.background, isLive: { [state] in
            !ticket.isCancelled && !epoch.isCancelled && state.generation == gen
        }) { [state, weak self] in
            let png = try? state.doc?.renderPagePng(pageIndex: page, dpi: dpi)
            let img = png.flatMap { UIImage(data: $0) }
            DispatchQueue.main.async {
                guard let self, !ticket.isCancelled, self.generation == gen else { return }
                if let img { self.renderCache.setObject(img, forKey: key) }
                done(img)
            }
        }
        return ticket
    }

    /// Drops every queued render (the pages view went away).
    func cancelRenders() {
        renderEpoch.cancel()
        renderEpoch = NexPdfTicket()
    }

    // MARK: misc

    func flash(_ s: String) {
        toast = s
        let shown = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [weak self] in
            if self?.toast == shown { self?.toast = nil }
        }
    }

    var baseName: String { (name as NSString).deletingPathExtension }

    /// Runs `work` on a private copy of the document, off the document queue, and comes back on
    /// the main thread (exports, reflow, OCR, signing). Only taking the copy waits for the
    /// queue, so renders and edits go on while it runs. `blocking` shows a modal overlay (for
    /// jobs whose result replaces the document); otherwise a badge.
    func background<T>(_ label: String, blocking: Bool = false, _ work: @escaping (NexPdfDocument) throws -> T,
                       done: @escaping (Result<T, Error>) -> Void) {
        guard hasDocument else { return }
        busyToken += 1
        let token = busyToken
        busy = label
        busyBlocking = blocking
        Task {
            let r: Result<T, Error>
            do {
                let copy = try await worker.perform { [state] () -> NexPdfDocument in
                    guard let d = state.doc else { throw ReaderError.noDocument }
                    return try d.copy(password: state.password)
                }
                r = await Self.offMain { Result { try work(copy) } }
            } catch {
                r = .failure(error)
            }
            if busyToken == token { busy = nil }
            done(r)
        }
    }

    // MARK: sharing

    /// Writes `data` under a safe file name in a directory of its own and opens the share sheet.
    /// The directory goes when the sheet closes (and with the reader).
    func share(_ data: Data, name: String) {
        let files = self.files
        Task {
            let r: Result<ShareItem, Error> = await Self.offMain {
                Result {
                    let dir = try files.newShareDir()
                    do {
                        return ShareItem(url: try NexPdfSafeFile.write(data, named: name, in: dir, fallback: "document"), dir: dir)
                    } catch {
                        files.removeShareDir(dir)
                        throw error
                    }
                }
            }
            switch r {
            case .success(let item): shareItem = item
            case .failure: flash(t("save_failed"))
            }
        }
    }

    func shareFinished(_ item: ShareItem) { files.removeShareDir(item.dir) }

    /// Writes the current PDF to a file in the caches directory for the host app (the reader is
    /// closing). Nil when there is no document or it cannot be saved.
    func exportForHost() async -> URL? {
        guard let data = await bytes() else { return nil }
        let name = self.name
        return await Self.offMain {
            let dir = (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory)
                .appendingPathComponent("NexPdfReader/results", isDirectory: true)
            guard let unique = try? NexPdfSafeFile.makeUniqueDirectory(in: dir) else { return nil }
            return try? NexPdfSafeFile.write(data, named: name, in: unique, fallback: "document.pdf")
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        let v = UInt64(s, radix: 16) ?? 0
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }

    var hexString: String {
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }
}

extension UIColor {
    convenience init(hex: String, alpha: CGFloat = 1) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        let v = UInt64(s, radix: 16) ?? 0
        self.init(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: alpha)
    }
}

#endif
