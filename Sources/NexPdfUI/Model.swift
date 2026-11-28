#if os(iOS)
import Foundation
import NexPdf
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

/// A saved hand-drawn signature: normalised strokes (0…1) as on Android: {c, a, w, s}.
struct SavedSignature: Codable, Identifiable, Equatable {
    var id = UUID()
    var c: String
    var a: Double
    var w: Double
    var s: [[Double]]
}

/// One document, its edit history and what the UI shows. All core calls run on `queue`
/// (NexPDF documents are not thread-safe); the UI only touches published state.
@MainActor
final class DocModel: ObservableObject {
    let queue = DispatchQueue(label: "com.nexdevit.nexpdf.demo.doc", qos: .userInitiated)
    private(set) var doc: NexPdfDocument?

    @Published var name = "NexPDF.pdf"
    /// Displayed page sizes in points (crop box, rotation and user unit applied).
    @Published var pageSizes: [CGSize] = []
    /// Per-page display geometry; convert through it, never through `pageSizes` alone.
    @Published var pageGeometry: [PageGeometry] = []
    @Published var pageVersions: [Int] = []
    @Published var currentPage = 0 {
        didSet { if oldValue != currentPage && hasDocument { NexUI.shared.emit(.pageChanged, ["page": currentPage + 1, "pageCount": pageCount]) } }
    }
    @Published var mode: Mode = .viewer {
        didSet { if oldValue != mode { resetTools(); NexUI.shared.emit(.modeChanged, ["mode": mode.rawValue]) } }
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
            for (k, v) in styles where oldValue[k] != v { NexUI.shared.remember(k, v) }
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
    @Published var busy: String?
    @Published var protected = false
    /// Stamp text chosen from annotationsConfig.stamps.
    @Published var stampLabel: String?

    /// The file exactly as opened: signatures are verified over the original bytes.
    private(set) var openedBytes = Data()
    private var undoStack: [Data] = []
    private var redoStack: [Data] = []
    var renderCache = NSCache<NSString, UIImage>()

    init() {
        applyConfig()
    }

    /// Tool styles and night mode from the UI configuration.
    func applyConfig() {
        loadingStyles = true
        for (k, _) in ANNOT_TOOLS where k != "Select" { styles[k] = NexUI.shared.initialStyle(k) }
        loadingStyles = false
        if let n = NexUI.shared.config.readerConfig?.nightMode { night = n }
        if hasDocument && !NexUI.shared.modes.contains(mode) { mode = NexUI.shared.initialMode }
    }

    var docInfo: [String: Any] { ["filename": name, "pageCount": pageCount, "canUndo": canUndo, "canRedo": canRedo] }

    var hasDocument: Bool { doc != nil }
    var pageCount: Int { pageSizes.count }

    // MARK: opening

    /// Opens a PDF (or Word / Excel / PowerPoint, converted). Throws `NexPdfError`; a password
    /// error is reported as `.passwordNeeded`.
    enum OpenError: Error { case passwordNeeded, failed(String) }

    func open(data: Data, name: String, password: String? = nil) throws {
        let d: NexPdfDocument
        do {
            d = try queue.sync { try NexPdfDocument.open(data: data, password: password) }
        } catch let e as NexPdfError {
            let m = e.message.lowercased()
            if m.contains("password") || m.contains("encrypt") { throw OpenError.passwordNeeded }
            throw OpenError.failed(e.message)
        }
        let office = data.starts(with: [0x50, 0x4B, 0x03, 0x04])
        // Pictures (JPEG, PNG, TIFF) are converted too: keep a .pdf name and no original bytes.
        let picture = data.starts(with: [0xFF, 0xD8, 0xFF]) || data.starts(with: [0x89, 0x50, 0x4E, 0x47])
            || data.starts(with: [0x49, 0x49, 0x2A, 0x00]) || data.starts(with: [0x4D, 0x4D, 0x00, 0x2A])
        let converted = office || picture
        adopt(d, name: converted ? (name as NSString).deletingPathExtension + ".pdf" : name, original: converted ? nil : data)
        if office { flash(t("office_converted")) }
    }

    private func adopt(_ d: NexPdfDocument, name: String, original: Data?) {
        doc = d
        self.name = name
        openedBytes = original ?? ((try? queue.sync { try d.saveBytes() }) ?? Data())
        undoStack.removeAll()
        redoStack.removeAll()
        updateUndo()
        selectedAnnot = nil
        searchHits = []
        hitIndex = -1
        currentPage = 0
        reloadGeometry()
        protected = ((try? queue.sync { try d.securityJson() }) ?? "").contains("\"encrypted\":true")
        mode = NexUI.shared.initialMode
        NexUI.shared.emit(.documentLoaded, docInfo)
    }

    /// Display geometry of `page` (a US Letter fallback while nothing is loaded).
    func geometry(_ page: Int) -> PageGeometry {
        pageGeometry[safe: page] ?? PageGeometry(size: pageSizes[safe: page] ?? CGSize(width: 612, height: 792))
    }

    func reloadGeometry() {
        guard let d = doc else { pageSizes = []; pageGeometry = []; return }
        let geo: [PageGeometry] = queue.sync {
            (0..<d.pages).map { i in (try? d.pageViewJson(pageIndex: i)).flatMap(PageGeometry.init(json:)) ?? PageGeometry(size: d.pageSize(i)) }
        }
        let sizes = geo.map(\.size)
        pageGeometry = geo
        pageSizes = sizes
        pageVersions = Array(repeating: (pageVersions.max() ?? 0) + 1, count: sizes.count)
        currentPage = min(currentPage, max(0, sizes.count - 1))
        renderCache.removeAllObjects()
        refreshOverlays()
    }

    // MARK: editing

    /// Runs an edit with undo. `page` nil = every page changed (or the page list did).
    @discardableResult
    func mutate(page: Int?, _ op: @escaping (NexPdfDocument) throws -> Void) -> Bool {
        guard let d = doc else { return false }
        let result: Result<Data?, Error> = queue.sync {
            let before = try? d.saveBytes()
            do { try op(d); return .success(before) } catch { return .failure(error) }
        }
        switch result {
        case .failure(let e):
            report(e)
            return false
        case .success(let before):
            if let before {
                undoStack.append(before)
                if undoStack.count > 25 { undoStack.removeFirst() }
                redoStack.removeAll()
            }
            changed(page: page)
            return true
        }
    }

    func report(_ e: Error) {
        if let e = e as? NexPdfError {
            flash(e.isLicense ? t("license_required") : e.message)
        } else {
            flash(t("action_failed"))
        }
    }

    private func changed(page: Int?) {
        let count: Int = queue.sync { doc?.pages ?? 0 }
        if let page, count == pageSizes.count {
            if page < pageVersions.count { pageVersions[page] += 1 }
            refreshOverlays(page: page)
        } else {
            reloadGeometry()
        }
        updateUndo()
        NexUI.shared.emit(.documentChanged, docInfo)
    }

    /// Forgets the snapshot of an edit that turned out to change nothing.
    func dropLastUndo() {
        guard !undoStack.isEmpty else { return }
        undoStack.removeLast()
        updateUndo()
    }

    func undo() { step(back: true) }
    func redo() { step(back: false) }

    /// Moves one snapshot between the undo and redo stacks and restores it.
    private func step(back: Bool) {
        guard let d = doc, let snapshot = back ? undoStack.popLast() : redoStack.popLast() else { flash(t("nothing")); return }
        if let now = try? queue.sync(execute: { try d.saveBytes() }) {
            if back { redoStack.append(now) } else { undoStack.append(now) }
        }
        if let restored = try? queue.sync(execute: { try NexPdfDocument.open(data: snapshot) }) {
            doc = restored
            selectedAnnot = nil
            reloadGeometry()
        }
        updateUndo()
        NexUI.shared.emit(.documentChanged, docInfo)
    }

    private func updateUndo() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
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

    func refreshOverlays(page: Int? = nil) {
        guard let d = doc else { return }
        let pages = page.map { [$0] } ?? Array(0..<pageSizes.count)
        if mode == .content && contentTool == "edit" {
            for p in pages { contentBlocks[p] = loadContent(d, p) }
        } else if page == nil {
            contentBlocks = [:]
        }
        if mode == .annotations && annotTool == "Select" {
            for p in pages { annotBoxes[p] = loadAnnots(d, p) }
        } else if page == nil {
            annotBoxes = [:]
        }
    }

    private func loadContent(_ d: NexPdfDocument, _ p: Int) -> [PdfBox] {
        guard let s = try? queue.sync(execute: { try d.pageContentJson(page: p) }),
              let arr = NexPdf.json(s) as? [[String: Any]] else { return [] }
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

    func loadAnnots(_ d: NexPdfDocument, _ p: Int) -> [PdfBox] {
        guard let s = try? queue.sync(execute: { try d.annotationsJson(pageIndex: p) }),
              let arr = NexPdf.json(s) as? [[String: Any]] else { return [] }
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

    // MARK: search

    func search(_ q: String) {
        guard let d = doc, !q.trimmingCharacters(in: .whitespaces).isEmpty else { searchHits = []; hitIndex = -1; return }
        let s = (try? queue.sync { try d.searchJson(query: q) }) ?? "[]"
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

    func stepHit(_ delta: Int) {
        guard !searchHits.isEmpty else { return }
        hitIndex = (hitIndex + delta + searchHits.count) % searchHits.count
        scrollRequest = searchHits[hitIndex].page
    }

    /// Set to a page index to make the page view scroll there.
    @Published var scrollRequest: Int?

    // MARK: rendering

    func renderKey(_ page: Int, _ px: Int) -> NSString { "\(page)-\(pageVersions[safe: page] ?? 0)-\(px)" as NSString }

    func render(page: Int, widthPx: Int, done: @escaping (UIImage?) -> Void) {
        guard let d = doc, page < pageSizes.count else { done(nil); return }
        let key = renderKey(page, widthPx)
        if let img = renderCache.object(forKey: key) { done(img); return }
        let dpi = max(48, min(300, Double(widthPx) * 72 / max(1, pageSizes[page].width)))
        queue.async { [weak self] in
            let png = try? d.renderPagePng(pageIndex: page, dpi: dpi)
            let img = png.flatMap { UIImage(data: $0) }
            DispatchQueue.main.async {
                guard let self, self.doc === d else { return }
                if let img { self.renderCache.setObject(img, forKey: key) }
                done(img)
            }
        }
    }

    // MARK: misc

    func flash(_ s: String) {
        toast = s
        let shown = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [weak self] in
            if self?.toast == shown { self?.toast = nil }
        }
    }

    func bytes() -> Data? { doc.flatMap { d in try? queue.sync { try d.saveBytes() } } }

    var baseName: String { (name as NSString).deletingPathExtension }

    /// Runs `work` on the document queue and comes back on the main thread (long jobs: OCR, signing).
    func background<T>(_ label: String, _ work: @escaping (NexPdfDocument) throws -> T, done: @escaping (Result<T, Error>) -> Void) {
        guard let d = doc else { return }
        busy = label
        queue.async {
            let r = Result { try work(d) }
            DispatchQueue.main.async { [weak self] in
                self?.busy = nil
                done(r)
            }
        }
    }

    func setDocument(_ d: NexPdfDocument, pushUndo: Bool) {
        if pushUndo, let now = bytes() {
            undoStack.append(now)
            redoStack.removeAll()
        }
        doc = d
        reloadGeometry()
        updateUndo()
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
