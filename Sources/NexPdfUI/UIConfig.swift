#if os(iOS)
import NexPdf
import SwiftUI
import UIKit

// MARK: - Configuration

/// The NexPDF UI configuration: the same JSON on Web, iOS, Android, Flutter and React Native
/// (sdks/ui-config/schema.json). Every field is optional; unknown keys and ids are ignored.
public struct NexPdfUIConfiguration: Codable, Equatable {
    public struct ModeConfig: Codable, Equatable {
        /// viewer, annotations, content, forms or redaction (other modes are web-only and ignored).
        public var initialMode: String?
        public var availableModes: [String]?
        /// Viewing only: no editing modes, undo/redo, open or editing menu rows.
        public var readOnly: Bool?
        public init(initialMode: String? = nil, availableModes: [String]? = nil, readOnly: Bool? = nil) {
            self.initialMode = initialMode; self.availableModes = availableModes; self.readOnly = readOnly
        }
    }

    public struct CustomItem: Codable, Equatable, Identifiable {
        public var id: String
        public var title: String
        /// An SF Symbol name, or one of the shared names (send, check, info, star, share, …).
        public var icon: String?
        /// top, toolbar or more (default).
        public var location: String?
        public var modes: [String]?
        public init(id: String, title: String, icon: String? = nil, location: String? = nil, modes: [String]? = nil) {
            self.id = id; self.title = title; self.icon = icon; self.location = location; self.modes = modes
        }
    }

    public struct ToolbarConfig: Codable, Equatable {
        public var hiddenItems: [String]?
        public var customItems: [CustomItem]?
        public init(hiddenItems: [String]? = nil, customItems: [CustomItem]? = nil) {
            self.hiddenItems = hiddenItems; self.customItems = customItems
        }
    }

    public struct AnnotationsConfig: Codable, Equatable {
        public var availableTools: [String]?
        public var defaultColor: String?
        public var defaultOpacity: Double?
        public var colorPalette: [String]?
        public var defaultFontSize: Double?
        public var stamps: [String]?
        /// Starting style per tool id (`ink`, `highlight`, …).
        public var presets: [String: ToolPreset]?
        /// Each tool remembers the last style the user picked (default true).
        public var rememberStyles: Bool?
        public init(availableTools: [String]? = nil, defaultColor: String? = nil, defaultOpacity: Double? = nil,
                    colorPalette: [String]? = nil, defaultFontSize: Double? = nil, stamps: [String]? = nil,
                    presets: [String: ToolPreset]? = nil, rememberStyles: Bool? = nil) {
            self.availableTools = availableTools; self.defaultColor = defaultColor; self.defaultOpacity = defaultOpacity
            self.colorPalette = colorPalette; self.defaultFontSize = defaultFontSize; self.stamps = stamps
            self.presets = presets; self.rememberStyles = rememberStyles
        }
    }

    /// The style an annotation tool starts with.
    public struct ToolPreset: Codable, Equatable {
        public var color: String?
        public var opacity: Double?
        /// Stroke width in points (ink, shapes, lines).
        public var width: Double?
        public var fontSize: Double?
        public init(color: String? = nil, opacity: Double? = nil, width: Double? = nil, fontSize: Double? = nil) {
            self.color = color; self.opacity = opacity; self.width = width; self.fontSize = fontSize
        }
    }

    public struct FormsConfig: Codable, Equatable {
        public var availableTools: [String]?
        public init(availableTools: [String]? = nil) { self.availableTools = availableTools }
    }

    public struct ReaderConfig: Codable, Equatable {
        public var layout: String?
        public var zoom: String?
        public var nightMode: Bool?
        public init(layout: String? = nil, zoom: String? = nil, nightMode: Bool? = nil) {
            self.layout = layout; self.zoom = zoom; self.nightMode = nightMode
        }
    }

    public struct Brand: Codable, Equatable {
        public var title: String?
        public var logoText: String?
        public var logoUrl: String?
    }

    public struct Language: Codable, Equatable {
        public var name: String
        public var strings: [String: String]?
    }

    public struct GlobalConfig: Codable, Equatable {
        /// system, light or dark.
        public var themeMode: String?
        /// "#RRGGBB".
        public var accentColor: String?
        /// en, pt, es, a code from `languages`, or "system".
        public var language: String?
        /// Per language: string key → replacement text.
        public var strings: [String: [String: String]]?
        public var languages: [String: Language]?
        public var brand: Brand?
        /// Web only.
        public var cssVariables: [String: String]?
        /// Web only.
        public var customCss: String?
        public init(themeMode: String? = nil, accentColor: String? = nil, language: String? = nil,
                    strings: [String: [String: String]]? = nil, languages: [String: Language]? = nil) {
            self.themeMode = themeMode; self.accentColor = accentColor; self.language = language
            self.strings = strings; self.languages = languages
        }
    }

    public var modeConfig: ModeConfig?
    public var toolbarConfig: ToolbarConfig?
    public var annotationsConfig: AnnotationsConfig?
    public var formsConfig: FormsConfig?
    public var readerConfig: ReaderConfig?
    public var globalConfig: GlobalConfig?

    public init(modeConfig: ModeConfig? = nil, toolbarConfig: ToolbarConfig? = nil, annotationsConfig: AnnotationsConfig? = nil,
                formsConfig: FormsConfig? = nil, readerConfig: ReaderConfig? = nil, globalConfig: GlobalConfig? = nil) {
        self.modeConfig = modeConfig; self.toolbarConfig = toolbarConfig; self.annotationsConfig = annotationsConfig
        self.formsConfig = formsConfig; self.readerConfig = readerConfig; self.globalConfig = globalConfig
    }

    public init(data: Data) throws { self = try JSONDecoder().decode(Self.self, from: data) }
    public init(json: String) throws { try self.init(data: Data(json.utf8)) }
    public init(contentsOf url: URL) throws { try self.init(data: Data(contentsOf: url)) }

    public func jsonData() throws -> Data { try JSONEncoder().encode(self) }
}

// MARK: - Events

/// What the reader reports to the host app. `type` and the `data` keys match the web SDK events.
public struct NexPdfUIEvent {
    public enum Kind: String {
        case documentLoaded, documentChanged, modeChanged, pageChanged, customItemTapped, closed
    }
    public let kind: Kind
    /// documentLoaded/documentChanged: filename, pageCount, canUndo, canRedo; modeChanged: mode;
    /// pageChanged: page (1-based), pageCount; customItemTapped: id, mode, page.
    public let data: [String: Any]
    public var type: String { kind.rawValue }
}

// MARK: - Runtime (applied configuration)

/// The configuration one reader is showing, resolved into what the views ask for. Each reader
/// has its own (`NexPdfReaderView` creates it and hands it down as the `nexUI` environment
/// value and through `DocModel.ui`), so two readers never see each other's configuration.
final class NexUI: ObservableObject {
    @Published private(set) var config: NexPdfUIConfiguration
    var onEvent: ((NexPdfUIEvent) -> Void)?
    /// Set while the reader is presented modally: a close button appears at the start of the top bar.
    @Published var onClose: (() -> Void)?
    /// This reader's strings are the ones `t()` uses (the reader on screen).
    private var active = false

    /// `activate`: make its strings current now (a reader about to be shown), so the first
    /// frame is already in the configured language.
    init(configuration: NexPdfUIConfiguration = .init(), onEvent: ((NexPdfUIEvent) -> Void)? = nil, activate: Bool = true) {
        config = configuration
        self.onEvent = onEvent
        if activate { self.activate() }
    }

    func apply(_ c: NexPdfUIConfiguration) {
        guard c != config else { return }
        config = c
        if active { activate() }
    }

    /// Makes this reader's language and strings current. The string table is process-wide (the
    /// views call `t()`): the reader that last appeared wins, which is the one the user sees.
    func activate() {
        active = true
        let g = config.globalConfig
        L10n.configure(language: g?.language, strings: g?.strings, languages: g?.languages)
    }

    func emit(_ kind: NexPdfUIEvent.Kind, _ data: [String: Any] = [:]) {
        guard let cb = onEvent else { return }
        let ev = NexPdfUIEvent(kind: kind, data: data)
        if Thread.isMainThread { cb(ev) } else { DispatchQueue.main.async { cb(ev) } }
    }

    var readOnly: Bool { config.modeConfig?.readOnly ?? false }

    /// Modes in display order, filtered by availableModes (readOnly: viewer only).
    var modes: [Mode] {
        if readOnly { return [.viewer] }
        guard let allowed = config.modeConfig?.availableModes, !allowed.isEmpty else { return Mode.allCases }
        // The configured order.
        let m = allowed.compactMap { Mode(rawValue: $0) }
        return m.isEmpty ? [.viewer] : m
    }

    var initialMode: Mode {
        if let s = config.modeConfig?.initialMode, let m = Mode(rawValue: s), modes.contains(m) { return m }
        return modes.contains(.viewer) ? .viewer : modes[0]
    }

    private static let implicitReadOnly: Set<String> = ["undo", "redo", "open", "menu.open", "pages", "menu.pageEditor"]

    /// A built-in item (toolbar id or menu.<id>) is hidden.
    func hidden(_ id: String) -> Bool {
        if config.toolbarConfig?.hiddenItems?.contains(id) == true { return true }
        if readOnly && Self.implicitReadOnly.contains(id) { return true }
        if id == "modeSwitcher" && modes.count < 2 { return true }
        return false
    }

    /// iOS tool key → shared schema id.
    static let annotIds: [String: String] = [
        "Note": "note", "Highlight": "highlight", "Underline": "underline", "Squiggly": "squiggly", "StrikeOut": "strikeout",
        "Ink": "ink", "InkHL": "inkHighlight", "Circle": "circle", "Square": "square", "Arrow": "arrow", "Line": "line",
        "Polygon": "polygon", "Cloud": "cloud", "FreeText": "freetext", "Callout": "callout", "Stamp": "stamp",
        "Signature": "signature", "ImageStamp": "image",
    ]

    func annotAllowed(_ key: String) -> Bool {
        guard key != "Select", let list = config.annotationsConfig?.availableTools else { return true }
        return list.contains(Self.annotIds[key] ?? key)
    }

    /// Annotation tools to show, in `availableTools` order when it is set (Select first).
    var annotTools: [(key: String, icon: String)] {
        guard let list = config.annotationsConfig?.availableTools else { return ANNOT_TOOLS }
        let picked = list.compactMap { id in ANNOT_TOOLS.first { Self.annotIds[$0.key] == id } }
        return ANNOT_TOOLS.filter { $0.key == "Select" } + picked
    }

    /// Form tools to show, in `availableTools` order when it is set.
    var formTools: [(key: String, icon: String)] {
        guard let list = config.formsConfig?.availableTools else { return FORM_TOOLS }
        return list.compactMap { id in FORM_TOOLS.first { $0.key == id } }
    }

    private var remembers: Bool { config.annotationsConfig?.rememberStyles ?? true }

    /// Saves the style the user picked for `tool`, so the tool starts with it next time.
    func remember(_ tool: String, _ style: ToolStyle) {
        guard remembers, tool != "Select" else { return }
        UserDefaults.standard.set(["color": style.hex, "opacity": style.opacity, "width": style.width], forKey: "nexpdf.style." + tool)
    }

    func formAllowed(_ key: String) -> Bool {
        guard let list = config.formsConfig?.availableTools else { return true }
        return list.contains(key)
    }

    func customItems(_ location: String, mode: Mode? = nil) -> [NexPdfUIConfiguration.CustomItem] {
        (config.toolbarConfig?.customItems ?? []).filter { item in
            (item.location ?? "more") == location && (mode == nil || item.modes == nil || item.modes!.contains(mode!.rawValue))
        }
    }

    var palette: [Color] {
        let list = (config.annotationsConfig?.colorPalette ?? []).filter(Self.isHex)
        return list.map { Color(hex: $0) }
    }

    var stamps: [String] {
        (config.annotationsConfig?.stamps ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map { String($0.prefix(40)) }
    }

    /// The style a tool starts with: the built-in default, recoloured by defaultColor/defaultOpacity.
    func initialStyle(_ tool: String) -> ToolStyle {
        var s = defaultStyle(tool)
        let a = config.annotationsConfig
        if let hex = a?.defaultColor, Self.isHex(hex) { s.color = Color(hex: hex) }
        if let o = a?.defaultOpacity {
            let v = min(1, max(0.05, o))
            s.opacity = (tool == "Highlight" || tool == "InkHL") ? min(s.opacity, v) : v
        }
        // Then the integrator's preset for the tool, then what the user last picked.
        if let p = a?.presets?[Self.annotIds[tool] ?? tool] {
            if let hex = p.color, Self.isHex(hex) { s.color = Color(hex: hex) }
            if let o = p.opacity { s.opacity = min(1, max(0.05, o)) }
            if let w = p.width, w > 0 { s.width = min(40, w) }
        }
        if remembers, let saved = UserDefaults.standard.dictionary(forKey: "nexpdf.style." + tool) {
            if let hex = saved["color"] as? String, Self.isHex(hex) { s.color = Color(hex: hex) }
            if let o = saved["opacity"] as? Double { s.opacity = min(1, max(0.05, o)) }
            if let w = saved["width"] as? Double, w > 0 { s.width = w }
        }
        return s
    }

    var colorScheme: ColorScheme? {
        switch config.globalConfig?.themeMode {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    var accent: Color? {
        guard let hex = config.globalConfig?.accentColor, Self.isHex(hex) else { return nil }
        return Color(hex: hex)
    }

    static func isHex(_ s: String) -> Bool {
        let h = s.hasPrefix("#") ? s.dropFirst() : Substring(s)
        return (h.count == 6 || h.count == 8) && h.allSatisfy(\.isHexDigit)
    }

    /// SF Symbol for a custom item: the shared names map to symbols, anything else is used as is.
    static func symbol(_ name: String?) -> String {
        let map = ["send": "paperplane", "check": "checkmark.circle", "info": "info.circle", "star": "star", "share": "square.and.arrow.up",
                   "download": "arrow.down.circle", "upload": "arrow.up.circle", "bookmark": "bookmark", "flag": "flag", "mail": "envelope",
                   "link": "link", "user": "person", "settings": "gearshape", "help": "questionmark.circle"]
        guard let n = name, !n.isEmpty else { return "circle.grid.2x2" }
        if let s = map[n] { return s }
        return UIImage(systemName: n) != nil ? n : "circle.grid.2x2"
    }
}

/// The reader's configuration, for views without a `DocModel` (rows, sheets, the signature pad).
private struct NexUIKey: EnvironmentKey {
    /// Defaults only; never changed (each reader passes its own).
    static let defaultValue = NexUI(activate: false)
}

extension EnvironmentValues {
    var nexUI: NexUI {
        get { self[NexUIKey.self] }
        set { self[NexUIKey.self] = newValue }
    }
}

// MARK: - Public entry points

/// What the reader hands back when it closes (see `NexPdfReaderViewController`'s `onFinish` and
/// `NexPdfReaderController.finish()`).
public struct NexPdfReaderResult {
    /// The document's file name (a converted Office file or picture gets `.pdf`).
    public let fileName: String
    /// The PDF with every change applied, saved in the app's caches directory
    /// (`Library/Caches/NexPdfReader/results/<UUID>/`). The app owns it: move or delete it when
    /// done. Nil when no document was open or it could not be saved.
    public let fileURL: URL?
    /// The document was changed (an edit, undo/redo, OCR, a signature) since it was opened.
    public let modified: Bool

    /// The saved bytes (reads `fileURL`).
    public var data: Data? { fileURL.flatMap { try? Data(contentsOf: $0) } }
}

/// Drives a reader from the host app (open, save, mode, page, undo). Pass it to `NexPdfReaderView`.
@MainActor
public final class NexPdfReaderController: ObservableObject {
    weak var model: DocModel?

    public init() {}

    public enum OpenError: Error { case passwordRequired, failed(String), notReady }

    /// Opens a PDF (or DOCX/XLSX/PPTX, converted).
    /// The file is parsed on the calling thread (so a wrong password throws here); the reader
    /// shows it right after. `open(data:name:password:) async` does not block.
    public func open(data: Data, name: String = "document.pdf", password: String? = nil) throws {
        guard let model else { throw OpenError.notReady }
        let d: NexPdfDocument
        do { d = try DocModel.openDocument(data: data, password: password) } catch DocModel.OpenError.passwordNeeded {
            throw OpenError.passwordRequired
        } catch DocModel.OpenError.failed(let m) { throw OpenError.failed(m) }
        Task { await model.adopt(d, data: data, name: name, password: password) }
    }

    /// The current PDF with every change applied. Waits for edits already queued (and blocks
    /// the calling thread meanwhile); prefer the `async` version.
    public func documentData() -> Data? { model?.bytesBlocking() }

    /// The current PDF with every change applied, without blocking.
    public func documentData() async -> Data? { await model?.bytes() }

    /// Opens a document without blocking the calling thread.
    public func open(data: Data, name: String = "document.pdf", password: String? = nil) async throws {
        guard let model else { throw OpenError.notReady }
        do { try await model.open(data: data, name: name, password: password) } catch DocModel.OpenError.passwordNeeded {
            throw OpenError.passwordRequired
        } catch DocModel.OpenError.failed(let m) { throw OpenError.failed(m) }
    }

    /// Saves the document for the host app: a file in the caches directory and whether it was
    /// changed. Nil while the reader shows no document.
    public func finish() async -> NexPdfReaderResult? {
        guard let model, model.hasDocument else { return nil }
        return NexPdfReaderResult(fileName: model.name, fileURL: await model.exportForHost(), modified: model.modified)
    }
    public var pageCount: Int { model?.pageCount ?? 0 }
    /// 1-based.
    public var currentPage: Int { (model?.currentPage ?? 0) + 1 }
    public var mode: String { model?.mode.rawValue ?? "viewer" }
    public var fileName: String { model?.name ?? "" }

    public func setMode(_ mode: String) {
        guard let model, let m = Mode(rawValue: mode), model.ui.modes.contains(m) else { return }
        model.mode = m
    }

    /// 1-based page number.
    public func goToPage(_ page: Int) {
        guard let model, model.pageCount > 0 else { return }
        let p = max(0, min(model.pageCount - 1, page - 1))
        model.currentPage = p
        model.scrollRequest = p
    }

    public func undo() { if let model, !model.ui.readOnly { model.undo() } }
    public func redo() { if let model, !model.ui.readOnly { model.redo() } }
}

/// The ready-made NexPDF reader (annotations, forms, content editing, redaction, signatures, …).
public struct NexPdfReaderView: View {
    let document: Data?
    let fileName: String
    let configuration: NexPdfUIConfiguration
    let controller: NexPdfReaderController?
    let onEvent: ((NexPdfUIEvent) -> Void)?
    /// The view controller's own configuration object (its close button lives there).
    let ui: NexUI?

    public init(document: Data? = nil, fileName: String = "document.pdf", configuration: NexPdfUIConfiguration = .init(),
                controller: NexPdfReaderController? = nil, onEvent: ((NexPdfUIEvent) -> Void)? = nil) {
        self.init(document: document, fileName: fileName, configuration: configuration, controller: controller, onEvent: onEvent, ui: nil)
    }

    init(document: Data?, fileName: String, configuration: NexPdfUIConfiguration, controller: NexPdfReaderController?,
         onEvent: ((NexPdfUIEvent) -> Void)?, ui: NexUI?) {
        self.document = document
        self.fileName = fileName
        self.configuration = configuration
        self.controller = controller
        self.onEvent = onEvent
        self.ui = ui
    }

    public var body: some View {
        ReaderRoot(document: document, fileName: fileName, configuration: configuration, controller: controller, onEvent: onEvent,
                   ui: ui ?? NexUI(configuration: configuration, onEvent: onEvent))
    }
}

/// Applies the configuration (colour scheme, accent) around the reader. Owns this reader's `NexUI`.
struct ReaderRoot: View {
    let document: Data?
    let fileName: String
    let configuration: NexPdfUIConfiguration
    let controller: NexPdfReaderController?
    let onEvent: ((NexPdfUIEvent) -> Void)?
    @StateObject private var ui: NexUI

    init(document: Data?, fileName: String, configuration: NexPdfUIConfiguration, controller: NexPdfReaderController?,
         onEvent: ((NexPdfUIEvent) -> Void)?, ui: @autoclosure @escaping () -> NexUI) {
        self.document = document
        self.fileName = fileName
        self.configuration = configuration
        self.controller = controller
        self.onEvent = onEvent
        _ui = StateObject(wrappedValue: ui())
    }

    var body: some View {
        ContentView(ui: ui, initialDocument: document, initialName: fileName, controller: controller)
            .environment(\.nexUI, ui)
            .preferredColorScheme(ui.colorScheme)
            .accentColor(ui.accent)
            .onAppear {
                ui.onEvent = onEvent
                ui.apply(configuration)
                ui.activate()
            }
            .onChange(of: configuration) { ui.apply($0) }
    }
}

/// UIKit wrapper, for UIKit apps and the Flutter / React Native bridges.
public final class NexPdfReaderViewController: UIHostingController<NexPdfReaderView> {
    public let controller: NexPdfReaderController
    private let ui: NexUI
    /// Called once when the reader is dismissed (or removed from its parent), after the `closed`
    /// event, with the document saved to a file in the caches directory and whether it was
    /// changed (nil when no document was open). Nothing is saved when it is not set.
    public var onFinish: ((NexPdfReaderResult?) -> Void)?
    private var finished = false

    /// `onFinish`: see the property.
    public init(document: Data? = nil, fileName: String = "document.pdf", configuration: NexPdfUIConfiguration = .init(),
                onEvent: ((NexPdfUIEvent) -> Void)? = nil, onFinish: ((NexPdfReaderResult?) -> Void)? = nil) {
        let c = NexPdfReaderController()
        let ui = NexUI(configuration: configuration, onEvent: onEvent)
        controller = c
        self.ui = ui
        self.onFinish = onFinish
        super.init(rootView: NexPdfReaderView(document: document, fileName: fileName, configuration: configuration, controller: c,
                                              onEvent: onEvent, ui: ui))
    }

    /// Builds the reader from configuration JSON (the shared schema). Invalid JSON falls back to the defaults.
    public convenience init(document: Data? = nil, fileName: String = "document.pdf", configurationJSON: String,
                            onEvent: ((NexPdfUIEvent) -> Void)? = nil, onFinish: ((NexPdfReaderResult?) -> Void)? = nil) {
        self.init(document: document, fileName: fileName, configuration: (try? NexPdfUIConfiguration(json: configurationJSON)) ?? .init(),
                  onEvent: onEvent, onFinish: onFinish)
    }

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Presented modally (React Native, Flutter, UIKit apps): offer a close button.
        if presentingViewController != nil && navigationController == nil {
            ui.onClose = { [weak self] in self?.dismiss(animated: true) }
        }
    }

    /// Leaving for good: dismissed (itself, or the container it is in), or removed from its
    /// parent (popped). Not when only covered (a push on top of it, a full-screen presentation).
    private var isClosing: Bool {
        var vc: UIViewController? = self
        while let c = vc {
            if c.isBeingDismissed || c.isMovingFromParent { return true }
            vc = c.parent
        }
        return false
    }

    public override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isClosing {
            ui.onClose = nil
            ui.emit(.closed, ["filename": controller.fileName])
            guard !finished, let onFinish else { return }
            finished = true
            // `controller` keeps the document model alive (strongly, for this task) until saved.
            let c = controller
            let model = c.model
            Task { @MainActor in
                let result = await c.finish()
                withExtendedLifetime(model) { onFinish(result) }
            }
        }
    }

    @available(*, unavailable)
    @MainActor required dynamic init?(coder aDecoder: NSCoder) { fatalError("init(coder:) is not supported") }
}
#endif
