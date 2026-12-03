#if os(iOS)
import NexPdf
import SwiftUI
import UniformTypeIdentifiers

/// Every sheet the app shows (one `.sheet(item:)`).
enum SheetKind: Identifiable {
    case more, pageEditor, bookmarks, attachments, info, properties, security, removePassword
    case signatureList, digitalSign, signaturesInfo, watermark, headerFooter, bates, ocr, measure, background, forms
    case reflow(String)
    case textEdit(page: Int, block: PdfBox, isNew: Bool)
    case note(page: Int, rect: CGRect, existing: PdfBox?)
    case freeText(page: Int, rect: CGRect, kind: String)
    case annotStyle
    case share(ShareItem)
    /// "Add signature" for the signature field with this name.
    case fieldSignature(String)

    var id: String {
        switch self {
        case .fieldSignature(let name): return "fsig" + name
        case .reflow: return "reflow"
        case .textEdit(let p, let b, _): return "text\(p)\(b.id)"
        case .note(let p, let r, _): return "note\(p)\(r)"
        case .freeText(let p, let r, _): return "ft\(p)\(r)"
        case .share(let item): return "share\(item.id)"
        default: return String(describing: self)
        }
    }
}

/// What the shared file importer is choosing a file for.
enum ImportPurpose { case open, certificate, attachment, stampImage, backgroundImage, formData }

/// A yes / no question.
let REDACT_PATTERNS = ["email", "phone", "credit-card", "iban", "pt-nif", "us-ssn", "ipv4", "url", "date"]

struct Confirm: Identifiable {
    let id = UUID()
    var title: String
    var message: String
    var action: String
    var destructive = false
    var run: () -> Void
}

struct ContentView: View {
    var initialDocument: Data? = nil
    var initialName = "document.pdf"
    var controller: NexPdfReaderController? = nil
    @StateObject var model: DocModel
    @ObservedObject var ui: NexUI

    init(ui: NexUI, initialDocument: Data? = nil, initialName: String = "document.pdf", controller: NexPdfReaderController? = nil) {
        self.ui = ui
        self.initialDocument = initialDocument
        self.initialName = initialName
        self.controller = controller
        _model = StateObject(wrappedValue: DocModel(ui: ui))
        _recovery = SceneStorage(wrappedValue: "", "nexpdf.reader.recovery." + initialName)
    }
    /// The edited document to bring back when the scene is restored after the system ended the
    /// process (`DocModel.Recovery`; the file is written when the app goes to the background).
    /// Restored by SwiftUI scenes; in a UIKit host it lasts as long as the view.
    @SceneStorage private var recovery: String
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) var sizeClass
    @State var sheet: SheetKind?
    @State var confirm: Confirm?
    @State var importing = false
    @State var importPurpose = ImportPurpose.open
    @State var importTypes: [UTType] = [.pdf]
    @State var searching = false
    @State var query = ""
    @State var passwordFor: (Data, String, DocModel.Recovery?)?
    /// Text (0) or regular-expression (1) prompt of Find & redact.
    @State var redactPrompt: Int32?
    @State var redactQuery = ""
    @State var password = ""
    @State var passwordWrong = false
    @State var pendingStamp: (rgba: Data, w: Int, h: Int)?
    @State var pendingCert: Data?
    @State var importDone: ((URL) -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if searching { searchBar }
            ZStack(alignment: .bottom) {
                if model.hasDocument {
                    PagesView(model: model) { handle($0) }
                        .ignoresSafeArea(edges: .bottom)
                } else {
                    emptyState
                }
                VStack(spacing: 8) {
                    if let toast = model.toast {
                        Text(toast).font(.subheadline).foregroundColor(.white)
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .background(Capsule().fill(Color.black.opacity(0.82)))
                            .transition(.opacity)
                            .accessibilityIdentifier("toast")
                    }
                    if model.hasDocument { pageChip }
                }
                .padding(.bottom, 10)
                .animation(.easeInOut(duration: 0.2), value: model.toast)
            }
            if model.hasDocument && (model.mode != .viewer || !ui.customItems("toolbar", mode: .viewer).isEmpty) {
                ToolStrip(model: model, sheet: $sheet, onStamp: pickStampImage, onMeasure: { sheet = .measure },
                          onFindRedact: { mode, pattern in
                              if let pattern { confirmRedactMatches(pattern, mode: mode, label: t("rd_" + pattern)) }
                              else { redactQuery = ""; redactPrompt = mode }
                          })
            }
        }
        .overlay(busyOverlay)
        .sheet(item: $sheet) { s in sheetView(s).environment(\.nexUI, ui).accentColor(ui.accent).preferredColorScheme(ui.colorScheme) }
        .fileImporter(isPresented: $importing, allowedContentTypes: importTypes) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            imported(url)
        }
        .alert(confirm?.title ?? "", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), presenting: confirm) { c in
            Button(c.action, role: c.destructive ? .destructive : nil) { c.run() }
            Button(t("cancel"), role: .cancel) {}
        } message: { c in Text(c.message) }
        .alert(redactPrompt == 1 ? t("rd_regex") : t("rd_text"), isPresented: Binding(get: { redactPrompt != nil }, set: { if !$0 { redactPrompt = nil } })) {
            TextField(redactPrompt == 1 ? "[A-Z]{3}-\\d+" : t("rd_text_hint"), text: $redactQuery)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Button(t("redact_apply"), role: .destructive) {
                let q = redactQuery.trimmingCharacters(in: .whitespaces)
                let mode = redactPrompt ?? 0
                if !q.isEmpty { DispatchQueue.main.async { confirmRedactMatches(q, mode: mode, label: q) } }
            }
            Button(t("cancel"), role: .cancel) {}
        }
        .alert(t("pw_title"), isPresented: Binding(get: { passwordFor != nil }, set: { if !$0 { passwordFor = nil } })) {
            SecureField(t("password"), text: $password)
            Button(t("pw_open")) { retryPassword() }
            Button(t("cancel"), role: .cancel) {
                password = ""
                // Not unlocking the recovery copy: show the document the reader was given.
                if passwordFor?.2 != nil, !model.hasDocument {
                    passwordFor = nil
                    DispatchQueue.main.async { openInitial() }
                }
            }
        } message: {
            Text(passwordWrong ? t("pw_wrong") : t("pw_msg", passwordFor?.1 ?? ""))
        }
        .onAppear {
            controller?.model = model
            guard !model.hasDocument else { return }
            if let r = DocModel.Recovery(recovery) {
                Task {
                    if let d = await DocModel.recoveryData(r) { open(d, r.name, restored: r) } else { openInitial() }
                }
            } else {
                openInitial()
            }
        }
        // Keeps what the scene stores up to date before it is saved (it is, on the way to the background).
        .onChange(of: scenePhase) { phase in if phase != .active { recovery = model.recoveryInfo } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            recovery = model.recoveryInfo
        }
        .onChange(of: ui.config) { _ in model.applyConfig() }
        .onOpenURL { url in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let d = try? Data(contentsOf: url) { open(d, url.lastPathComponent) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nexContentTapped)) { n in
            if let (page, block) = n.object as? (Int, PdfBox) { sheet = .textEdit(page: page, block: block, isNew: false) }
        }
        .onReceive(model.$shareItem) { item in
            guard let item else { return }
            model.shareItem = nil
            // Lets a sheet that has just been dismissed (its action started the job) finish closing.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { present(.share(item)) }
        }
        .onReceive(model.$signatureRequest) { name in
            guard let name else { return }
            model.signatureRequest = nil
            present(.fieldSignature(name))
        }
    }

    /// Shows the picture from "Add signature" in the signature field `name` (not a digital signature).
    func applyFieldSignature(_ name: String, _ px: SignaturePixels) {
        guard let f = model.formFields.first(where: { $0.name == name }) else { return }
        model.setSignatureAppearance(f, rgba: px.rgba, width: px.width, height: px.height) { ok in
            if ok { model.flash(t("sig_added")) }
        }
    }

    // MARK: chrome

    var topBar: some View {
        HStack(spacing: 4) {
            if let close = ui.onClose, !ui.hidden("close") {
                iconButton("xmark", t("close"), enabled: true) { close() }
                    .accessibilityIdentifier("readerClose")
            }
            if !ui.hidden("modeSwitcher") {
            Menu {
                ForEach(ui.modes) { m in
                    Button { model.mode = m; hintFor(m) } label: { Label(t(m.rawValue), systemImage: m.icon) }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: model.mode.icon)
                    Text(t(model.mode.rawValue)).font(.subheadline.weight(.semibold)).lineLimit(1).fixedSize()
                    Image(systemName: "chevron.down").font(.caption2)
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(Capsule().fill(Color.accentColor.opacity(0.12)))
            }
            .layoutPriority(2)
            .accessibilityIdentifier("modeMenu")
            .disabled(!model.hasDocument)
            }
            Spacer(minLength: 4)
            if sizeClass == .regular {
                Text(model.name).font(.footnote).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
            }
            Group {
                if !ui.hidden("undo") { iconButton("arrow.uturn.backward", t("undo"), enabled: model.canUndo) { model.undo() } }
                if !ui.hidden("redo") { iconButton("arrow.uturn.forward", t("redo"), enabled: model.canRedo) { model.redo() } }
                if !ui.hidden("search") {
                    iconButton("magnifyingglass", t("search"), enabled: model.hasDocument) {
                        searching.toggle()
                        if !searching { model.search("") }
                    }
                }
                if !ui.hidden("pages") { iconButton("square.grid.2x2", t("thumbnails"), enabled: model.hasDocument) { sheet = .pageEditor } }
                ForEach(ui.customItems("top")) { item in
                    iconButton(NexUI.symbol(item.icon), item.title, enabled: true) { customTapped(item.id) }
                        .accessibilityIdentifier("custom." + item.id)
                }
                if !ui.hidden("more") { iconButton("ellipsis.circle", t("more"), enabled: true) { sheet = .more } }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Color(UIColor.systemBackground))
        .overlay(Divider(), alignment: .bottom)
    }

    func customTapped(_ id: String) {
        ui.emit(.customItemTapped, ["id": id, "mode": model.mode.rawValue, "page": model.currentPage + 1])
    }

    func iconButton(_ icon: String, _ label: String, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 17)).frame(width: 36, height: 36)
        }
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    var searchBar: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundColor(.secondary)
            TextField(t("search_hint"), text: $query).textFieldStyle(.plain).submitLabel(.search)
                .onSubmit { model.search(query) }
                .accessibilityIdentifier("searchField")
            if !model.searchHits.isEmpty {
                Text("\(model.hitIndex + 1)/\(model.searchHits.count)").font(.caption).foregroundColor(.secondary)
                Button { model.stepHit(-1) } label: { Image(systemName: "chevron.up") }
                Button { model.stepHit(1) } label: { Image(systemName: "chevron.down") }
            }
        }
        .padding(8)
        .background(Color(UIColor.secondarySystemBackground))
    }

    var pageChip: some View {
        Text(t("page_of", model.currentPage + 1, model.pageCount))
            .font(.caption.monospacedDigit()).foregroundColor(.white)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Capsule().fill(Color.black.opacity(0.55)))
    }

    var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "doc.richtext").font(.system(size: 46)).foregroundColor(.secondary)
            Text(t("no_document")).foregroundColor(.secondary)
            if !ui.hidden("open") { Button(t("open")) { pick(.open) }.buttonStyle(.borderedProminent) }
            if Bundle.main.url(forResource: "sample", withExtension: "pdf") != nil { Button(t("open_sample")) { openSample() } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(UIColor.systemGroupedBackground))
    }

    @ViewBuilder var busyOverlay: some View {
        if let label = model.busy, !model.busyBlocking {
            // Work on a private copy (an export): the reader stays usable.
            VStack {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(label).font(.footnote)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Capsule().fill(Color(UIColor.secondarySystemBackground)))
                .padding(.top, 52)
                Spacer()
            }
            .allowsHitTesting(false)
            .accessibilityIdentifier("busyBadge")
        } else if let label = model.busy {
            ZStack {
                Color.black.opacity(0.25).ignoresSafeArea()
                VStack(spacing: 12) {
                    ProgressView()
                    Text(label).font(.subheadline)
                }
                .padding(24)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color(UIColor.systemBackground)))
            }
        }
    }

    func hintFor(_ m: Mode) {
        switch m {
        case .annotations: model.flash(t("hint_select"))
        case .forms: model.flash(t("hint_form"))
        case .content: model.flash(t("hint_content"))
        case .redaction: model.flash(t("hint_redact"))
        case .viewer: break
        }
    }

    // MARK: opening

    func openInitial() {
        recovery = ""
        if let d = initialDocument { open(d, initialName) } else { openSample() }
    }

    func openSample() {
        guard !model.hasDocument, let url = Bundle.main.url(forResource: "sample", withExtension: "pdf"),
              let d = try? Data(contentsOf: url) else { return }
        open(d, "sample.pdf")
    }

    /// `restored`: a recovery copy (see `recovery`); a password-protected one asks again.
    func open(_ data: Data, _ name: String, password: String? = nil, restored: DocModel.Recovery? = nil) {
        Task {
            do {
                try await model.open(data: data, name: name, password: password, restored: restored)
                recovery = model.recoveryInfo
                passwordFor = nil
                self.password = ""
                passwordWrong = false
                if !NexPdf.isLicensed("viewer") { model.flash(t("license_missing")) }
            } catch DocModel.OpenError.passwordNeeded {
                passwordWrong = password != nil
                passwordFor = (data, name, restored)
            } catch {
                model.flash(t(name.lowercased().hasSuffix(".pdf") ? "open_failed" : "office_failed"))
            }
        }
    }

    func retryPassword() {
        guard let (d, n, r) = passwordFor else { return }
        let pw = password
        password = ""
        passwordFor = nil
        DispatchQueue.main.async { open(d, n, password: pw, restored: r) }
    }

    func pick(_ purpose: ImportPurpose, done: ((URL) -> Void)? = nil) {
        importPurpose = purpose
        importDone = done
        switch purpose {
        case .open:
            importTypes = [.pdf] + ["docx", "xlsx", "pptx"].compactMap { UTType(filenameExtension: $0) } + [.jpeg, .png, .tiff]
        case .certificate: importTypes = [UTType(filenameExtension: "p12"), UTType(filenameExtension: "pfx"), .data].compactMap { $0 }
        case .attachment: importTypes = [.item]
        case .stampImage, .backgroundImage: importTypes = [.image]
        case .formData: importTypes = ["fdf", "xfdf", "json"].compactMap { UTType(filenameExtension: $0) } + [.json, .xml, .data]
        }
        // A sheet may be closing: present the picker once it is gone.
        DispatchQueue.main.asyncAfter(deadline: .now() + (sheet == nil ? 0 : 0.5)) { importing = true }
        sheet = nil
    }

    func imported(_ url: URL) {
        if let done = importDone { importDone = nil; done(url); return }
        guard let data = try? Data(contentsOf: url) else { model.flash(t("action_failed")); return }
        switch importPurpose {
        case .open: open(data, url.lastPathComponent)
        case .stampImage:
            guard let img = UIImage(data: data), let px = rgbaPixels(img, maxSide: 900) else { model.flash(t("action_failed")); return }
            pendingStamp = (px.data, px.w, px.h)
            model.mode = .annotations
            model.annotTool = "ImageStamp"
            model.flash(t("sig_place").replacingOccurrences(of: t("signature").lowercased(), with: t("image").lowercased()))
        default: break
        }
    }

    func pickStampImage() { pick(.stampImage) }

    // MARK: gestures → edits

    func handle(_ g: PageGesture) {
        let m = model
        switch g {
        case .moved(let page, let box, let dx, let dy):
            if m.mode == .content {
                let move: (NexPdfDocument) throws -> Void = box.isImage
                    ? { d in
                        _ = try d.transformImage(page: page, id: box.key, llx: box.rect.minX + dx, lly: box.rect.minY + dy, urx: box.rect.maxX + dx, ury: box.rect.maxY + dy)
                    }
                    : { d in
                        _ = try d.editText(page: page, id: box.key, changeJson: String(format: "{\"dx\":%.2f,\"dy\":%.2f}", locale: Locale(identifier: "en_US_POSIX"), dx, dy))
                    }
                m.mutate(page: page, move) { ok in if ok { m.flash(t("content_moved")) } }
                m.selectedAnnot = nil
            } else {
                let parts = box.key.split(separator: ":").compactMap { Int($0) }
                guard parts.count == 2 else { return }
                m.mutate(page: page, { d in _ = try d.moveAnnotation(num: UInt32(parts[0]), generation: UInt16(parts[1]), dx: dx, dy: dy) }) { ok in
                    guard ok else { return }
                    m.flash(t("moved"))
                    var b = box
                    b.rect = b.rect.offsetBy(dx: dx, dy: dy)
                    m.selectedAnnot = (page, b)
                }
            }
        case .tap:
            break
        case .ink(let page, let pts):
            guard let tool = m.annotTool, let st = m.styles[tool] else { return }
            let coords = pts.map { String(format: "%.2f,%.2f", locale: Locale(identifier: "en_US_POSIX"), $0.x, $0.y) }.joined(separator: ";")
            m.mutate(page: page) { d in _ = try d.addInk(pageIndex: page, colorHex: st.hex, strokeWidth: st.width, opacity: st.opacity, coords: coords) }
        case .line(let page, let a, let b):
            if m.measureKind == "distance" { finishMeasure(page: page, points: [a, b]); return }
            guard let tool = m.annotTool, let st = m.styles[tool] else { return }
            if hypot(b.x - a.x, b.y - a.y) < 4 { return }
            m.mutate(page: page) { d in
                _ = try d.addLine(pageIndex: page, kind: tool, colorHex: st.hex, opacity: st.opacity, strokeWidth: st.width, x1: a.x, y1: a.y, x2: b.x, y2: b.y)
            }
        case .box(let page, var r, let isTap):
            // Default sizes and clamping are worked out as displayed (display points, top-left
            // origin), then mapped back to PDF space: right on rotated / cropped pages too.
            let geo = m.geometry(page), size = geo.size
            var v = geo.rectToView(r)
            if m.measureKind == "area" {
                if isTap { return }
                finishMeasure(page: page, points: [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)])
                return
            }
            if m.mode == .annotations && m.annotTool == "Signature" { placeSignature(page: page, at: CGPoint(x: v.midX, y: v.midY)); return }
            if m.mode == .annotations && m.annotTool == "ImageStamp" { placeImageStamp(page: page, view: v, isTap: isTap); return }
            var tap = isTap
            if m.mode == .annotations && (m.annotTool == "Note" || m.annotTool == "Stamp") {
                tap = true
                v = CGRect(x: v.minX, y: v.minY, width: 0, height: 0)
            }
            if tap {
                var w: CGFloat = 140, h: CGFloat = 28
                if m.mode == .annotations {
                    switch m.annotTool ?? "" {
                    case "Note": w = 24; h = 24
                    case "Stamp": w = 120; h = 36
                    case "Circle", "Square", "Polygon", "Cloud": w = 90; h = 70
                    default: break
                    }
                } else if m.mode == .forms && (m.formTool == "checkbox" || m.formTool == "radio") {
                    w = 18; h = 18
                } else if m.mode == .redaction {
                    return
                }
                let left = max(0, min(size.width - w, v.midX - w / 2))
                let top = max(0, min(size.height - h, v.midY - h / 2))
                v = CGRect(x: left, y: top, width: w, height: h)
            } else {
                if v.width < 10 { v.size.width = min(size.width - v.minX, 80) }
                if v.height < 12 { v.size.height = min(size.height - v.minY, 16) }
            }
            r = geo.rectToPdf(v)
            switch m.mode {
            case .annotations:
                guard let tool = m.annotTool else { return }
                if tool == "FreeText" || tool == "Callout" { sheet = .freeText(page: page, rect: r, kind: tool); return }
                if tool == "Note" { sheet = .note(page: page, rect: r, existing: nil); return }
                guard let st = m.styles[tool] else { return }
                let contents = tool == "Stamp" ? (m.stampLabel ?? ui.stamps.first ?? t("stamp_default")) : ""
                m.mutate(page: page) { d in
                    _ = try d.addAnnotation(pageIndex: page, kind: tool, colorHex: st.hex, opacity: st.opacity, contents: contents, llx: r.minX, lly: r.minY, urx: r.maxX, ury: r.maxY)
                }
            case .forms:
                guard let kind = m.formTool else { return }
                let name = kind + "_" + String(Int(Date().timeIntervalSince1970 * 1000) % 100_000, radix: 36)
                m.mutate(page: page) { d in _ = try d.addFormField(pageIndex: page, kind: kind, name: name, llx: r.minX, lly: r.minY, urx: r.maxX, ury: r.maxY) }
            case .content:
                if m.contentTool == "add" {
                    var b = PdfBox(rect: geo.rectToPdf(CGRect(x: v.minX, y: v.minY, width: 200, height: 14)))
                    b.size = 12
                    sheet = .textEdit(page: page, block: b, isNew: true)
                }
            case .redaction:
                let white = m.redactWhite
                confirm = Confirm(title: t("redact_title"), message: t("redact_msg"), action: t("redact_apply"), destructive: true) {
                    m.mutate(page: page, { d in _ = try d.applyRedaction(pageIndex: page, llx: r.minX, lly: r.minY, urx: r.maxX, ury: r.maxY, fillWhite: white ? 1 : 0) }) { ok in
                        if ok { m.flash(t("redacted")) }
                    }
                }
            case .viewer:
                break
            }
        }
    }

    func confirmRedactMatches(_ query: String, mode: Int32, label: String) {
        let m = model
        let white = m.redactWhite
        confirm = Confirm(title: t("redact_title"), message: label + "\n\n" + t("redact_msg"), action: t("redact_apply"), destructive: true) {
            let n = Box<Int32>(0)
            m.mutate(page: nil, { d in n.value = try d.redactMatches(query: query, mode: mode, fillWhite: white ? 1 : 0) }) { ok in
                guard ok else { return }
                if n.value == 0 { m.dropLastUndo() }
                m.flash(t("redacted_n").replacingOccurrences(of: "{n}", with: String(n.value)))
            }
        }
    }

    /// `p`: centre in display points (top-left origin).
    func placeSignature(page: Int, at p: CGPoint) {
        guard let sig = model.pendingSignature else { sheet = .signatureList; return }
        let geo = model.geometry(page), size = geo.size
        let aspect = max(0.3, sig.a)
        var w = 150.0, h = 150.0 / aspect
        if h > 70 { h = 70; w = h * aspect }
        let left = max(4, min(size.width - w - 4, p.x - w / 2))
        let top = max(4, min(size.height - h - 4, p.y - h / 2))
        let (ink, width) = sig.pdfStrokes(view: CGRect(x: left, y: top, width: w, height: h), geometry: geo)
        model.mutate(page: page, { d in _ = try d.addInkSignature(pageIndex: page, colorHex: sig.c, strokeWidth: width, strokes: ink) }) { ok in
            guard ok else { return }
            model.flash(t("sig_added"))
            model.annotTool = "Select"
            model.refreshOverlays()
        }
    }

    /// `view`: the tapped / dragged box in display points (top-left origin).
    func placeImageStamp(page: Int, view: CGRect, isTap: Bool) {
        guard let st = pendingStamp else { return }
        let geo = model.geometry(page), size = geo.size
        let aspect = Double(st.w) / Double(max(1, st.h))
        var v = view
        if isTap || v.width < 20 {
            var w = min(200.0, size.width * 0.4), h = w / aspect
            if h > 200 { h = 200; w = h * aspect }
            v = CGRect(x: max(0, min(size.width - w, view.midX - w / 2)), y: max(0, min(size.height - h, view.midY - h / 2)), width: w, height: h)
        } else {
            v.size.height = v.width / aspect
        }
        let r = geo.rectToPdf(v)
        pendingStamp = nil
        model.mutate(page: page, { d in
            _ = try d.addImageStamp(page: page, llx: r.minX, lly: r.minY, urx: r.maxX, ury: r.maxY, rgba: st.rgba, width: UInt32(st.w), height: UInt32(st.h), opacity: 1)
        }) { ok in
            if !ok { pendingStamp = st; return }
            model.flash(t("image_stamp_added"))
            model.annotTool = "Select"
            model.refreshOverlays()
        }
    }

    func finishMeasure(page: Int, points: [CGPoint]) {
        let kind = model.measureKind ?? "distance"
        model.measureKind = nil
        let unit = MeasureUnit.current
        let pts = points.map { String(format: "[%.2f,%.2f]", locale: Locale(identifier: "en_US_POSIX"), $0.x, $0.y) }.joined(separator: ",")
        let json = "{\"kind\":\"\(kind)\",\"points\":[\(pts)],\"unit\":\"\(unit.name)\",\"per_point\":\(unit.perPoint),\"color\":\"#2F54D6\"}"
        let out = Box("")
        model.mutate(page: page, { d in out.value = try d.addMeasurement(page: page, json: json) }) { ok in
            guard ok else { return }
            let text = (NexPdf.json(out.value) as? [String: Any])?["text"] as? String ?? ""
            confirm = Confirm(title: t("measure_result"), message: text, action: t("ok")) {}
        }
    }
}

/// The per-mode tool row at the bottom.
struct ToolStrip: View {
    @ObservedObject var model: DocModel
    private var ui: NexUI { model.ui }
    @Binding var sheet: SheetKind?
    var onStamp: () -> Void
    var onMeasure: () -> Void
    /// Find & redact: mode 0 (text prompt), 1 (regex prompt) or 2 with a pattern id.
    var onFindRedact: (Int32, String?) -> Void = { _, _ in }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            if model.mode == .annotations, let sel = model.selectedAnnot, model.annotTool == "Select" {
                selectionBar(sel)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) { tools }.padding(.horizontal, 10).padding(.vertical, 8)
            }
            .accessibilityIdentifier("toolStrip")
        }
        .background(Color(UIColor.systemBackground))
    }

    @ViewBuilder var tools: some View {
        switch model.mode {
        case .annotations:
            ForEach(ui.annotTools, id: \.key) { tool in
                chip(tool.icon, t(tool.key) == tool.key ? tool.key : t(tool.key), on: model.annotTool == tool.key) {
                    if tool.key == "Signature" {
                        if model.pendingSignature == nil { sheet = .signatureList }
                        model.annotTool = "Signature"
                        model.flash(t("sig_place"))
                    } else {
                        model.annotTool = tool.key
                        model.selectedAnnot = nil
                        if tool.key == "Select" { model.flash(t("hint_select")) }
                    }
                    model.refreshOverlays()
                }
            }
            Divider().frame(height: 26)
            if ui.annotAllowed("ImageStamp") { chip("photo", t("image_stamp"), on: model.annotTool == "ImageStamp", action: onStamp) }
            if !ui.hidden("menu.measure") { chip("ruler", t("measure"), on: model.measureKind != nil, action: onMeasure) }
            if let tool = model.annotTool, model.styles[tool] != nil {
                chip("paintpalette", t("style"), on: false) { sheet = .annotStyle }
            }
        case .forms:
            ForEach(ui.formTools, id: \.key) { tool in
                chip(tool.icon, t(tool.key), on: model.formTool == tool.key) {
                    model.formTool = model.formTool == tool.key ? nil : tool.key
                }
            }
            Divider().frame(height: 26)
            if !ui.hidden("menu.formsData") { chip("pencil.and.list.clipboard", t("fill_fields"), on: false) { sheet = .forms } }
        case .content:
            chip("character.cursor.ibeam", t("edit_text"), on: model.contentTool == "edit") { model.contentTool = "edit"; model.refreshOverlays(); model.flash(t("hint_content")) }
            chip("textformat.size", t("add_text"), on: model.contentTool == "add") { model.contentTool = "add"; model.refreshOverlays() }
        case .redaction:
            chip("rectangle.dashed", t("mark_redact"), on: model.redactArmed) { model.redactArmed.toggle() }
            chip("rectangle.fill", t("fill_black"), on: !model.redactWhite) { model.redactWhite = false }
            chip("rectangle", t("fill_white"), on: model.redactWhite) { model.redactWhite = true }
            Divider().frame(height: 26)
            Menu {
                Button(t("rd_text")) { onFindRedact(0, nil) }
                Button(t("rd_regex")) { onFindRedact(1, nil) }
                Divider()
                ForEach(REDACT_PATTERNS, id: \.self) { p in
                    Button(t("rd_" + p)) { onFindRedact(2, p) }
                }
            } label: {
                Label(t("find_redact"), systemImage: "text.magnifyingglass").font(.caption)
                    .padding(.horizontal, 10).padding(.vertical, 6)
            }
            .accessibilityIdentifier("findRedact")
        case .viewer:
            EmptyView()
        }
        let custom = ui.customItems("toolbar", mode: model.mode)
        if !custom.isEmpty {
            if model.mode != .viewer { Divider().frame(height: 26) }
            ForEach(custom) { item in
                chip(NexUI.symbol(item.icon), item.title, on: false) {
                    ui.emit(.customItemTapped, ["id": item.id, "mode": model.mode.rawValue, "page": model.currentPage + 1])
                }
                .accessibilityIdentifier("custom." + item.id)
            }
        }
    }

    func selectionBar(_ sel: (page: Int, box: PdfBox)) -> some View {
        HStack(spacing: 18) {
            Text(sel.box.kind).font(.footnote.weight(.semibold))
            Spacer()
            if ["Text", "FreeText", "Callout", "Note"].contains(sel.box.kind) || !sel.box.text.isEmpty {
                Button { sheet = .note(page: sel.page, rect: sel.box.rect, existing: sel.box) } label: { Image(systemName: "square.and.pencil") }
                    .accessibilityLabel(t("edit"))
            }
            Button(role: .destructive) {
                let parts = sel.box.key.split(separator: ":").compactMap { Int($0) }
                guard parts.count == 2 else { return }
                model.mutate(page: sel.page, { d in _ = try d.removeAnnotation(pageIndex: sel.page, num: UInt32(parts[0]), generation: UInt16(parts[1])) }) { ok in
                    guard ok else { return }
                    model.selectedAnnot = nil
                    model.flash(t("deleted"))
                }
            } label: { Image(systemName: "trash") }
                .accessibilityLabel(t("delete"))
            Button { model.selectedAnnot = nil } label: { Image(systemName: "xmark") }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.08))
    }

    func chip(_ icon: String, _ label: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 17))
                Text(label).font(.system(size: 10)).lineLimit(1)
            }
            .frame(minWidth: 56).padding(.vertical, 5).padding(.horizontal, 4)
            .foregroundColor(on ? .white : .primary)
            .background(RoundedRectangle(cornerRadius: 9).fill(on ? Color.accentColor : Color(UIColor.secondarySystemBackground)))
        }
        .accessibilityLabel(label)
    }
}

/// A value an edit running on the document queue hands back to its completion.
final class Box<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

/// Pixels of an image, scaled to at most `maxSide`: RGBA, 8 bits per channel.
func rgbaPixels(_ img: UIImage, maxSide: CGFloat) -> (data: Data, w: Int, h: Int)? {
    guard let cg = img.cgImage else { return nil }
    let scale = min(1, maxSide / CGFloat(max(cg.width, cg.height)))
    let w = max(1, Int(CGFloat(cg.width) * scale)), h = max(1, Int(CGFloat(cg.height) * scale))
    var buf = [UInt8](repeating: 0, count: w * h * 4)
    guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    // Un-premultiply so semi-transparent edges keep their colour.
    for i in stride(from: 0, to: buf.count, by: 4) {
        let a = Int(buf[i + 3])
        if a > 0 && a < 255 {
            for c in 0..<3 { buf[i + c] = UInt8(min(255, Int(buf[i + c]) * 255 / a)) }
        }
    }
    return (Data(buf), w, h)
}

func rgbPixels(_ img: UIImage, maxSide: CGFloat) -> (data: Data, w: Int, h: Int)? {
    guard let px = rgbaPixels(img, maxSide: maxSide) else { return nil }
    var out = Data(capacity: px.w * px.h * 3)
    px.data.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
        for i in stride(from: 0, to: b.count, by: 4) { out.append(contentsOf: [b[i], b[i + 1], b[i + 2]]) }
    }
    return (out, px.w, px.h)
}

enum MeasureUnit {
    static let all: [(name: String, perPoint: String)] = [("mm", "0.3527778"), ("cm", "0.03527778"), ("in", "0.01388889"), ("pt", "1")]
    static var current: (name: String, perPoint: String) {
        let u = UserDefaults.standard.string(forKey: "measure_unit") ?? "mm"
        return all.first { $0.name == u } ?? all[0]
    }
}

#endif
