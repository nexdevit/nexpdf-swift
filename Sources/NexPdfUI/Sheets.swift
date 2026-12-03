#if os(iOS)
@_spi(UI) import NexPdf
import SwiftUI
import UniformTypeIdentifiers
import WebKit

extension ContentView {
    @ViewBuilder func sheetView(_ s: SheetKind) -> some View {
        switch s {
        case .more: MoreSheet(host: self)
        case .pageEditor: PageEditorSheet(model: model)
        case .bookmarks: BookmarksSheet(model: model)
        case .attachments: AttachmentsSheet(model: model, host: self)
        case .info: InfoSheet(model: model)
        case .properties: PropertiesSheet(model: model)
        case .security: SecuritySheet(model: model, host: self)
        case .removePassword: RemovePasswordSheet(model: model)
        case .signatureList:
            SignatureListSheet { sig in
                model.pendingSignature = sig
                model.mode = .annotations
                model.annotTool = "Signature"
                model.flash(t("sig_place"))
            }
        case .digitalSign: DigitalSignSheet(model: model, host: self)
        case .signaturesInfo: SignaturesInfoSheet(model: model, host: self)
        case .watermark: WatermarkSheet(model: model)
        case .headerFooter: HeaderFooterSheet(model: model)
        case .bates: BatesSheet(model: model)
        case .ocr: OcrSheet(model: model)
        case .measure: MeasureSheet(model: model)
        case .background: BackgroundSheet(model: model, host: self)
        case .forms: FormsSheet(model: model, host: self)
        case .reflow(let html): ReflowSheet(html: html)
        case .textEdit(let page, let block, let isNew): TextEditSheet(model: model, page: page, block: block, isNew: isNew)
        case .note(let page, let rect, let existing): NoteSheet(model: model, page: page, rect: rect, existing: existing)
        case .freeText(let page, let rect, let kind): FreeTextSheet(model: model, page: page, rect: rect, kind: kind)
        case .annotStyle: StyleSheet(model: model)
        case .share(let item): ShareSheet(item: item) { model.shareFinished(item) }
        case .fieldSignature(let name): AddSignatureSheet { px in applyFieldSignature(name, px) }
        }
    }

    /// Writes `data` to a temporary file (safe name, own directory) and opens the share sheet.
    func share(_ data: Data, name: String) { model.share(data, name: name) }

    /// Shows a sheet, waiting for the current one to close first.
    func present(_ s: SheetKind) {
        if sheet == nil {
            sheet = s
        } else {
            sheet = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { sheet = s }
        }
    }

    func ask(_ c: Confirm) {
        sheet = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { confirm = c }
    }
}

// MARK: - common pieces

struct SheetScaffold<Content: View>: View {
    let title: String
    var action: String?
    var actionDisabled = false
    var onAction: (() -> Void)?
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(action == nil ? t("close") : t("cancel")) { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        if let action {
                            Button(action) { onAction?(); dismiss() }.disabled(actionDisabled)
                        }
                    }
                }
        }
        .navigationViewStyle(.stack)
    }
}

/// The system share sheet for one temporary file; `onDone` (which deletes the file's directory)
/// runs once, when the activity finishes or the sheet goes away.
struct ShareSheet: UIViewControllerRepresentable {
    let item: ShareItem
    let onDone: () -> Void

    final class Coordinator {
        let onDone: () -> Void
        private var done = false
        init(_ onDone: @escaping () -> Void) { self.onDone = onDone }
        func finish() {
            guard !done else { return }
            done = true
            onDone()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onDone) }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: [item.url], applicationActivities: nil)
        let c = context.coordinator
        vc.completionWithItemsHandler = { _, _, _, _ in c.finish() }
        return vc
    }

    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}

    static func dismantleUIViewController(_ vc: UIActivityViewController, coordinator: Coordinator) { coordinator.finish() }
}

struct Row: View {
    let icon: String
    let title: String
    var tint: Color = .accentColor
    /// Shared menu id (toolbarConfig.hiddenItems "menu.<id>").
    var menuId: String? = nil
    /// Changes the document: hidden in read-only mode.
    var edits = false
    let action: () -> Void
    @Environment(\.nexUI) private var ui
    var visible: Bool {
        if let id = menuId, ui.hidden("menu." + id) || (["open", "share"].contains(id) && ui.hidden(id)) { return false }
        return !(edits && ui.readOnly)
    }
    var body: some View {
        if visible {
            Button(action: action) {
                Label { Text(title).foregroundColor(.primary) } icon: { Image(systemName: icon).foregroundColor(tint) }
            }
            .accessibilityIdentifier("row." + title)
        }
    }
}

// MARK: - More menu

struct MoreSheet: View {
    let host: ContentView
    var model: DocModel { host.model }
    var ui: NexUI { model.ui }

    var body: some View {
        SheetScaffold(title: t("more")) {
            List {
                Section {
                    Row(icon: "folder", title: t("open"), menuId: "open") { host.pick(.open) }
                    if model.hasDocument {
                        Row(icon: "square.and.arrow.up", title: t("save_as"), menuId: "share") {
                            model.background(t("save_as")) { d in try d.saveBytes() } done: { r in
                                switch r {
                                case .success(let data): host.share(data, name: model.name)
                                case .failure(let e): model.report(e); host.sheet = nil
                                }
                            }
                        }
                        Row(icon: "info.circle", title: t("doc_info"), menuId: "info") { host.present(.info) }
                        Row(icon: "doc.text", title: t("properties"), menuId: "properties", edits: true) { host.present(.properties) }
                    }
                }
                if model.hasDocument {
                    Section {
                        Row(icon: "moon", title: t("night") + (model.night ? " ✓" : ""), menuId: "nightMode") {
                            model.night.toggle()
                            UserDefaults.standard.set(model.night, forKey: "night")
                            host.sheet = nil
                        }
                        Row(icon: "book", title: t("reflow"), menuId: "reflow") { reflow() }
                        Row(icon: "bookmark", title: t("bookmarks"), menuId: "outline") { host.present(.bookmarks) }
                        Row(icon: "paperclip", title: t("attachments"), menuId: "attachments") { host.present(.attachments) }
                        Row(icon: "square.grid.2x2", title: t("page_editor"), menuId: "pageEditor", edits: true) { host.present(.pageEditor) }
                    }
                    Section {
                        Row(icon: "signature", title: t("sig_hand"), menuId: "handSignature", edits: true) { host.present(.signatureList) }
                        Row(icon: "checkmark.seal", title: t("sign"), menuId: "digitalSign", edits: true) { host.present(.digitalSign) }
                        Row(icon: "shield.lefthalf.filled", title: t("signatures"), menuId: "signatures") { host.present(.signaturesInfo) }
                        Row(icon: "lock", title: t("security"), menuId: "security", edits: true) { host.present(.security) }
                        if model.protected { Row(icon: "lock.open", title: t("pw_remove"), menuId: "security", edits: true) { host.present(.removePassword) } }
                    }
                    Section {
                        Row(icon: "text.viewfinder", title: t("ocr"), menuId: "ocr", edits: true) { host.present(.ocr) }
                        Row(icon: "ruler", title: t("measure"), menuId: "measure", edits: true) { host.present(.measure) }
                        Row(icon: "photo", title: t("image_stamp"), menuId: "imageStamp", edits: true) { host.pickStampImage() }
                        Row(icon: "paintbrush", title: t("background"), menuId: "background", edits: true) { host.present(.background) }
                        Row(icon: "drop", title: t("watermark"), menuId: "watermark", edits: true) { host.present(.watermark) }
                        Row(icon: "text.alignleft", title: t("header_footer"), menuId: "headerFooter", edits: true) { host.present(.headerFooter) }
                        Row(icon: "number", title: t("bates"), menuId: "bates", edits: true) { host.present(.bates) }
                        Row(icon: "pencil.and.list.clipboard", title: t("fill_fields"), menuId: "formsData", edits: true) { host.present(.forms) }
                    }
                    Section {
                        Row(icon: "square.stack.3d.down.right", title: t("flatten"), menuId: "flatten", edits: true) {
                            host.ask(Confirm(title: t("flatten"), message: t("flatten_msg"), action: t("flatten")) {
                                let n = Box<Int32>(0)
                                model.mutate(page: nil, { d in n.value = try d.flattenAnnotations(pageIndex: -1); n.value += (try? d.flattenForms()) ?? 0 }) { ok in
                                    if ok { model.flash(t("flatten_done", Int(n.value))) }
                                }
                            })
                        }
                        Row(icon: "speedometer", title: t("optimize"), menuId: "compress", edits: true) {
                            let report = Box("")
                            model.mutate(page: nil, { d in report.value = try d.optimize() }) { ok in
                                guard ok else { return }
                                let o = NexPdf.json(report.value) as? [String: Any] ?? [:]
                                model.flash(t("optimize_done", (o["streams_compressed"] as? Int) ?? 0, (o["objects_removed"] as? Int) ?? 0))
                            }
                            host.sheet = nil
                        }
                        Row(icon: "archivebox", title: t("pdfa"), menuId: "pdfa", edits: true) {
                            host.ask(Confirm(title: t("pdfa"), message: t("pdfa_msg"), action: t("apply")) {
                                model.mutate(page: nil, { d in _ = try d.convertPdfa() }) { ok in if ok { model.flash(t("pdfa_done")) } }
                            })
                        }
                    }
                    Section {
                        Row(icon: "doc.richtext", title: t("export_docx"), menuId: "export") { export(ext: "docx") { try $0.toDocx() } }
                        Row(icon: "tablecells", title: t("export_xlsx"), menuId: "export") { export(ext: "xlsx") { try $0.toXlsx() } }
                        Row(icon: "rectangle.on.rectangle", title: t("export_pptx"), menuId: "export") { export(ext: "pptx") { try $0.toPptx() } }
                        Row(icon: "text.badge.checkmark", title: t("export_xfdf"), menuId: "export") { export(ext: "xfdf") { Data(try $0.exportXfdf().utf8) } }
                    }
                }
                let custom = ui.customItems("more")
                if !custom.isEmpty {
                    Section {
                        ForEach(custom) { item in
                            Row(icon: NexUI.symbol(item.icon), title: item.title) {
                                host.sheet = nil
                                ui.emit(.customItemTapped, ["id": item.id, "mode": model.mode.rawValue, "page": model.currentPage + 1])
                            }
                        }
                    }
                }
                if !ui.hidden("license") {
                Section(t("license_state")) {
                    let st = NexPdf.licenseStatus
                    Text(NexPdf.isLicensed("viewer") ? "\(st["licensee"] as? String ?? "NexPDF") · \(st["edition"] as? String ?? "")" : t("license_missing"))
                        .font(.footnote).foregroundColor(.secondary)
                    Text("NexPDF \(NexPdf.version)").font(.footnote).foregroundColor(.secondary)
                }
                }
            }
        }
    }

    func reflow() {
        model.background(t("reflow")) { d in try d.toReflowHtml(optionsJson: "{\"images\":true,\"title\":\"\"}") } done: { r in
            switch r {
            case .success(let html) where !html.isEmpty: host.present(.reflow(html))
            default: model.flash(t("reflow_failed")); host.sheet = nil
            }
        }
    }

    func export(ext: String, _ work: @escaping (NexPdfDocument) throws -> Data) {
        model.background(t(ext == "xfdf" ? "export_xfdf" : "export_" + ext)) { d in try work(d) } done: { r in
            switch r {
            case .success(let data): host.share(data, name: model.baseName + "." + ext)
            case .failure(let e): model.report(e); host.sheet = nil
            }
        }
    }
}

// MARK: - page editor

struct PageEditorSheet: View {
    @ObservedObject var model: DocModel
    @State private var selected: Set<Int> = []
    @State private var confirmDelete = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(title: t("page_editor")) {
            VStack(spacing: 0) {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], spacing: 14) {
                        ForEach(0..<model.pageCount, id: \.self) { i in
                            VStack(spacing: 4) {
                                ZStack(alignment: .topTrailing) {
                                    PageThumb(model: model, page: i, version: model.pageVersions[safe: i] ?? 0)
                                    .frame(height: 130)
                                    .background(Color.white)
                                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(selected.contains(i) ? Color.accentColor : Color.gray.opacity(0.3), lineWidth: selected.contains(i) ? 3 : 1))
                                    if selected.contains(i) {
                                        Image(systemName: "checkmark.circle.fill").foregroundColor(.accentColor).background(Circle().fill(.white)).padding(4)
                                    }
                                }
                                Text("\(i + 1)").font(.caption).foregroundColor(i == model.currentPage ? .accentColor : .secondary)
                            }
                            .onTapGesture { if selected.contains(i) { selected.remove(i) } else { selected.insert(i) } }
                            .onLongPressGesture { model.currentPage = i; model.scrollRequest = i; dismiss() }
                        }
                    }
                    .padding()
                }
                Divider()
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 18) {
                        tool("checklist", t("select_all")) { selected = selected.count == model.pageCount ? [] : Set(0..<model.pageCount) }
                        tool("plus.rectangle", t("insert")) { edit(nil) { d in _ = try d.addBlankPage(); let last = d.pages - 1; if let s = sel.max(), s + 1 < last { _ = try d.movePage(from: last, to: s + 1) } } }
                        tool("rotate.right", t("rotate"), needs: true) { edit(sel) { d in for p in sel { _ = try d.rotatePage(pageIndex: p, degrees: 90) } } }
                        tool("plus.square.on.square", t("duplicate"), needs: true) { edit(nil) { d in for p in sel.sorted(by: >) { _ = try d.duplicatePage(pageIndex: p) } } }
                        tool("arrow.up", t("move_up"), needs: true) { moveSel(-1) }
                        tool("arrow.down", t("move_down"), needs: true) { moveSel(1) }
                        tool("arrow.up.arrow.down", t("reverse")) { edit(nil) { d in _ = try d.reversePages() } }
                        tool("square.and.arrow.up.on.square", t("extract"), needs: true) { extract() }
                        tool("trash", t("delete"), needs: true, role: .destructive) { confirmDelete = true }
                    }
                    .padding(.horizontal).padding(.vertical, 10)
                }
            }
            .alert(t("delete_title"), isPresented: $confirmDelete) {
                Button(t("delete"), role: .destructive) {
                    if sel.count >= model.pageCount { model.flash(t("keep_one")); return }
                    edit(nil) { d in for p in sel.sorted(by: >) { _ = try d.deletePage(pageIndex: p) } }
                }
                Button(t("cancel"), role: .cancel) {}
            } message: { Text(t("delete_msg", sel.count)) }
        }
    }

    private var sel: [Int] { selected.sorted() }

    func tool(_ icon: String, _ label: String, needs: Bool = false, role: ButtonRole? = nil, _ action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            VStack(spacing: 3) { Image(systemName: icon).font(.system(size: 18)); Text(label).font(.system(size: 10)) }
        }
        .disabled(needs && selected.isEmpty)
    }

    /// One undoable step: when a page of the selection fails, the pages done before it are
    /// put back too (`DocModel.edit`).
    func edit(_ pages: [Int]?, _ op: @escaping (NexPdfDocument) throws -> Void) {
        model.mutate(page: nil, op) { ok in
            if ok && pages == nil { selected = [] }
        }
    }

    func moveSel(_ delta: Int) {
        let s = sel
        guard let first = s.first, let last = s.last, first + delta >= 0, last + delta < model.pageCount else { return }
        let order = delta < 0 ? s : s.reversed()
        model.mutate(page: nil, { d in for p in order { _ = try d.movePage(from: p, to: p + delta) } }) { ok in
            if ok { selected = Set(s.map { $0 + delta }) }
        }
    }

    func extract() {
        let idx = sel.map { UInt32($0) }
        model.background(t("extract")) { d in try d.extractPages(indices: idx).saveBytes() } done: { r in
            switch r {
            case .success(let out):
                dismiss()
                model.share(out, name: model.baseName + "-pages.pdf")
            case .failure: model.flash(t("action_failed"))
            }
        }
    }

}

/// One page thumbnail, re-rendered when the page changes.
struct PageThumb: View {
    @ObservedObject var model: DocModel
    let page: Int
    let version: Int
    @State private var image: UIImage?
    @State private var loaded = -1
    @State private var ticket: NexPdfTicket?

    var body: some View {
        ZStack {
            Color.white
            if let image { Image(uiImage: image).resizable().scaledToFit() }
        }
        .onAppear(perform: load)
        .onDisappear {
            // Scrolled out of the grid: drop the render if it has not started.
            ticket?.cancel()
            ticket = nil
            loaded = -1
        }
        .onChange(of: version) { _ in load() }
    }

    func load() {
        guard loaded != version else { return }
        loaded = version
        ticket?.cancel()
        ticket = model.render(page: page, widthPx: 260) { image = $0 }
    }
}

func topController() -> UIViewController? {
    var vc = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
    while let p = vc?.presentedViewController { vc = p }
    return vc
}

// MARK: - bookmarks

struct Bookmark: Identifiable { let id = UUID(); var title: String; var page: Int; var raw: [String: Any] }

struct BookmarksSheet: View {
    @ObservedObject var model: DocModel
    @State private var items: [Bookmark] = []
    @State private var adding = false
    @State private var newTitle = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(title: t("bookmarks")) {
            List {
                if items.isEmpty { Text(t("bookmarks_empty")).foregroundColor(.secondary) }
                ForEach(items) { b in
                    Button { model.currentPage = b.page; model.scrollRequest = b.page; dismiss() } label: {
                        HStack { Text(b.title).foregroundColor(.primary); Spacer(); Text(t("bookmark_page", b.page + 1)).font(.caption).foregroundColor(.secondary) }
                    }
                }
                .onDelete { idx in items.remove(atOffsets: idx); save() }
                Button { newTitle = t("bookmark_page", model.currentPage + 1); adding = true } label: { Label(t("bookmark_add"), systemImage: "plus") }
            }
            .onAppear(perform: load)
            .alert(t("bookmark_title"), isPresented: $adding) {
                TextField(t("bookmark_title"), text: $newTitle)
                Button(t("ok")) {
                    items.append(Bookmark(title: newTitle, page: model.currentPage, raw: [:]))
                    save()
                }
                Button(t("cancel"), role: .cancel) {}
            }
        }
    }

    func load() {
        model.read({ try $0.outlinesJson() }) { r in
            guard case .success(let s) = r else { return }
            let any = NexPdf.json(s)
            let arr = (any as? [[String: Any]]) ?? ((any as? [String: Any])?["children"] as? [[String: Any]]) ?? []
            items = arr.map { Bookmark(title: $0["title"] as? String ?? "", page: $0["page"] as? Int ?? 0, raw: $0) }
        }
    }

    func save() {
        let arr: [[String: Any]] = items.map { b in
            var o = b.raw
            o["title"] = b.title
            o["page"] = b.page
            return o
        }
        guard let data = try? JSONSerialization.data(withJSONObject: arr), let json = String(data: data, encoding: .utf8) else { return }
        model.mutate(page: model.currentPage) { d in _ = try d.setOutlinesJson(json: json) }
    }
}

// MARK: - attachments

struct AttachmentsSheet: View {
    @ObservedObject var model: DocModel
    let host: ContentView
    @State private var items: [[String: Any]] = []

    var body: some View {
        SheetScaffold(title: t("attachments")) {
            List {
                Section(footer: Text(items.isEmpty ? "" : t("att_hint"))) {
                    if items.isEmpty { Text(t("att_none")).foregroundColor(.secondary) }
                    ForEach(items.indices, id: \.self) { i in
                        let name = items[i]["name"] as? String ?? "file"
                        Button {
                            // The name comes from the PDF: `share` keeps only a safe last path component.
                            model.read({ try $0.attachmentData(name: name) }) { r in
                                switch r {
                                case .success(let data): host.share(data, name: name)
                                case .failure(let e): model.report(e)
                                }
                            }
                        } label: {
                            HStack {
                                Image(systemName: "doc")
                                Text(name).foregroundColor(.primary)
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount: Int64(items[i]["size"] as? Int ?? 0), countStyle: .file)).font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }
                    .onDelete { idx in
                        let names = idx.map { items[$0]["name"] as? String ?? "" }
                        model.mutate(page: nil, { d in for n in names { _ = try d.removeAttachment(name: n) } }) { _ in load() }
                    }
                    Button {
                        host.pick(.attachment) { url in
                            guard let data = try? Data(contentsOf: url) else { return }
                            let name = url.lastPathComponent
                            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
                            model.mutate(page: nil, { d in _ = try d.addAttachment(name: name, data: data, mime: mime) }) { ok in if ok { model.flash(t("att_added")) } }
                        }
                    } label: { Label(t("att_add"), systemImage: "plus") }
                }
            }
            .onAppear(perform: load)
        }
    }

    func load() {
        model.read({ try $0.attachmentsJson() }) { r in
            if case .success(let s) = r { items = NexPdf.json(s) as? [[String: Any]] ?? [] }
        }
    }
}

// MARK: - info & properties

struct InfoSheet: View {
    @ObservedObject var model: DocModel
    @State private var memory: Int?
    var body: some View {
        SheetScaffold(title: t("doc_info")) {
            List {
                LabeledRow(t("info_file"), model.name)
                LabeledRow(t("info_pages"), "\(model.pageCount)")
                if let s = model.pageSizes[safe: model.currentPage] {
                    LabeledRow(t("info_size"), String(format: "%.0f × %.0f pt (%.0f × %.0f mm)", s.width, s.height, s.width * 0.3528, s.height * 0.3528))
                }
                LabeledRow(t("info_engine"), "NexPDF \(NexPdf.version)")
                LabeledRow(t("info_memory"), memory.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .memory) } ?? "…")
                LabeledRow(t("security"), model.protected ? "AES" : "—")
            }
            .onAppear { model.read({ $0.memoryUsageBytes() }) { if case .success(let m) = $0 { memory = Int(m) } } }
        }
    }
}

struct LabeledRow: View {
    let k: String, v: String
    init(_ k: String, _ v: String) { self.k = k; self.v = v }
    var body: some View {
        HStack { Text(k); Spacer(); Text(v).foregroundColor(.secondary).multilineTextAlignment(.trailing) }
    }
}

struct PropertiesSheet: View {
    @ObservedObject var model: DocModel
    @State private var title = ""
    @State private var author = ""
    @State private var subject = ""
    @State private var keywords = ""
    var body: some View {
        SheetScaffold(title: t("properties"), action: t("sig_save"), onAction: save) {
            Form {
                TextField(t("meta_title"), text: $title)
                TextField(t("meta_author"), text: $author)
                TextField(t("meta_subject"), text: $subject)
                TextField(t("meta_keywords"), text: $keywords)
            }
            .onAppear {
                model.read({ try $0.metadataJson() }) { r in
                    guard case .success(let s) = r, let o = NexPdf.json(s) as? [String: Any] else { return }
                    title = o["title"] as? String ?? ""
                    author = o["author"] as? String ?? ""
                    subject = o["subject"] as? String ?? ""
                    keywords = o["keywords"] as? String ?? ""
                }
            }
        }
    }
    func save() {
        let (a, b, c, d) = (title, author, subject, keywords)
        model.mutate(page: nil, { doc in _ = try doc.setMetadata(title: a, author: b, subject: c, keywords: d) }) { ok in if ok { model.flash(t("saved")) } }
    }
}

// MARK: - security

struct SecuritySheet: View {
    @ObservedObject var model: DocModel
    let host: ContentView
    @State private var pw = ""
    @State private var pw2 = ""
    var error: String? {
        if pw.count < 6 { return t("password_short") }
        if pw != pw2 { return t("password_mismatch") }
        return nil
    }
    var body: some View {
        SheetScaffold(title: t("security"), action: t("sig_save"), actionDisabled: error != nil, onAction: save) {
            Form {
                Section(footer: Text(t("security_msg"))) {
                    SecureField(t("password"), text: $pw)
                    SecureField(t("password_confirm"), text: $pw2)
                    if let e = error, !pw.isEmpty { Text(e).font(.caption).foregroundColor(.red) }
                }
            }
        }
    }
    func save() {
        let p = pw
        // `background` hands over a private copy (opened with the session password, if any).
        model.background(t("security")) { copy -> Data in
            _ = try copy.encryptAes256(userPw: p, ownerPw: p + "-owner")
            return try copy.saveBytes()
        } done: { r in
            switch r {
            case .success(let out): host.share(out, name: model.baseName + "-protected.pdf")
            case .failure(let e): model.report(e)
            }
        }
    }
}

struct RemovePasswordSheet: View {
    @ObservedObject var model: DocModel
    @State private var pw = ""
    var body: some View {
        SheetScaffold(title: t("pw_remove"), action: t("apply"), actionDisabled: pw.isEmpty, onAction: {
            let p = pw
            model.mutate(page: nil, { d in _ = try d.removePassword(password: p) }) { ok in
                guard ok else { return }
                model.protected = false
                model.flash(t("pw_removed"))
            }
        }) {
            Form { Section(footer: Text(t("pw_remove_msg"))) { SecureField(t("pw_owner"), text: $pw) } }
        }
    }
}

// MARK: - digital signatures

struct DigitalSignSheet: View {
    @ObservedObject var model: DocModel
    let host: ContentView
    @AppStorage("sign.name") private var name = ""
    @AppStorage("sign.reason") private var reason = ""
    @AppStorage("sign.location") private var location = ""
    @AppStorage("sign.visible") private var visible = true
    @AppStorage("sign.tsa") private var tsa = false
    @AppStorage("sign.tsaUrl") private var tsaUrl = "http://timestamp.digicert.com"
    @AppStorage("sign.ltv") private var ltv = false
    @State private var cert: Data?
    @State private var certName = ""
    @State private var certPassword = ""
    @State private var certError: String?

    var body: some View {
        SheetScaffold(title: t("sign"), action: t("sign_save"), actionDisabled: cert != nil && certError != nil, onAction: sign) {
            Form {
                Section(footer: Text(t("sign_msg"))) {
                    Button {
                        host.pick(.certificate) { url in
                            guard let d = try? Data(contentsOf: url) else { return }
                            host.pendingCert = d
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { host.present(.digitalSign) }
                        }
                    } label: { Label(cert == nil ? t("sign_cert_none") : certName, systemImage: "person.badge.key") }
                    if cert != nil {
                        SecureField(t("sign_password"), text: $certPassword).onChange(of: certPassword) { _ in checkCert() }
                        if let e = certError { Text(e).font(.caption).foregroundColor(.red) }
                    }
                }
                Section {
                    TextField(t("sign_name"), text: $name)
                    TextField(t("sign_reason"), text: $reason)
                    TextField(t("sign_location"), text: $location)
                }
                Section {
                    Toggle(t("sign_visible"), isOn: $visible)
                    Toggle(t("sign_tsa"), isOn: $tsa)
                    if tsa { TextField(t("sign_tsa_url"), text: $tsaUrl).keyboardType(.URL).autocapitalization(.none) }
                    Toggle(t("sign_ltv"), isOn: $ltv)
                }
            }
            .onAppear {
                if let c = host.pendingCert { cert = c; certName = t("sign_cert_pick"); checkCert() }
            }
        }
    }

    func checkCert() {
        guard let c = cert else { return }
        do {
            let info = try NexPdf.pkcs12InfoJson(data: c, password: certPassword)
            let o = NexPdf.json(info) as? [String: Any] ?? [:]
            certName = (o["subject_cn"] as? String) ?? (o["cn"] as? String) ?? certName
            certError = nil
        } catch let e as NexPdfError {
            certError = e.message.lowercased().contains("password") || e.message.lowercased().contains("mac") ? t("sign_bad_password") : t("sign_bad_cert")
        } catch { certError = t("sign_bad_cert") }
    }

    func sign() {
        var o: [String: Any] = [:]
        if !name.isEmpty { o["name"] = name }
        if !reason.isEmpty { o["reason"] = reason }
        if !location.isEmpty { o["location"] = location }
        if tsa && !tsaUrl.isEmpty { o["tsa_url"] = tsaUrl }
        if ltv { o["ltv"] = true }
        let page = model.currentPage
        if visible, page < model.pageSizes.count {
            // Bottom-right corner of the page as displayed, mapped to PDF space.
            let geo = model.geometry(page), size = geo.size
            let w = min(230, size.width - 72), h = 70.0, m = 36.0
            let r = geo.rectToPdf(CGRect(x: size.width - m - w, y: size.height - m - h, width: w, height: h))
            var ap: [String: Any] = ["page": page, "rect": [r.minX, r.minY, r.maxX, r.maxY], "text": t("sign_ap_text")]
            if let hand = SignatureStore.load().first { ap["ink"] = hand.normalisedInk }
            o["appearance"] = ap
        }
        guard let json = (try? JSONSerialization.data(withJSONObject: o)).flatMap({ String(data: $0, encoding: .utf8) }) else { return }
        let c = cert, pw = certPassword, who = name.isEmpty ? certName : name
        model.background(t("sign_working"), blocking: true) { d -> Data in
            if let c { return try d.signPkcs12(p12: c, password: pw, optionsJson: json) }
            return try d.signPkcs12(p12: Data(), password: nil, optionsJson: json)
        } done: { r in
            host.pendingCert = nil
            switch r {
            case .success(let signed):
                Task {
                    // Reopened with the session password: a signed copy of an encrypted file is encrypted.
                    if await model.replaceDocument(data: signed, pushUndo: true) { model.flash(t("sign_done", who)) }
                    host.share(signed, name: model.baseName + "-signed.pdf")
                }
            case .failure(let e): model.report(e)
            }
        }
    }
}

struct SignaturesInfoSheet: View {
    @ObservedObject var model: DocModel
    let host: ContentView
    @State private var sigs: [[String: Any]] = []
    @State private var loaded = false

    var body: some View {
        SheetScaffold(title: t("signatures")) {
            List {
                if loaded && sigs.isEmpty { Text(t("signatures_none")).foregroundColor(.secondary) }
                ForEach(sigs.indices, id: \.self) { i in sigRow(sigs[i]) }
                if !sigs.isEmpty {
                    Section(footer: Text(t("sig_saved_hint"))) {
                        Row(icon: "shield", title: t("sig_add_ltv")) {
                            model.background(t("sig_add_ltv")) { d -> Data in
                                let src = try d.saveBytes()
                                return try NexPdf.addLtv(data: src)
                            } done: { r in
                                switch r {
                                case .success(let out): host.share(out, name: model.baseName + "-ltv.pdf")
                                case .failure(let e): model.report(e)
                                }
                            }
                        }
                    }
                }
            }
            .onAppear {
                let opened = model.openedBytes
                Task {
                    let bytes = await model.bytes() ?? opened
                    let s = await DocModel.offMain { (try? NexPdf.verifySignaturesJson(data: bytes)) ?? "[]" }
                    sigs = NexPdf.json(s) as? [[String: Any]] ?? []
                    loaded = true
                }
            }
        }
    }

    @ViewBuilder func sigRow(_ s: [String: Any]) -> some View {
        let valid = (s["valid"] as? Bool) ?? (s["integrity"] as? Bool) ?? false
        VStack(alignment: .leading, spacing: 4) {
            Label(valid ? t("sig_valid") : t("sig_invalid"), systemImage: valid ? "checkmark.seal.fill" : "xmark.seal.fill")
                .foregroundColor(valid ? .green : .red).font(.subheadline.weight(.semibold))
            if let n = s["signer"] as? String ?? s["name"] as? String { Text(n).font(.body) }
            if let tm = s["signing_time"] as? String ?? s["time"] as? String { Text("\(t("sig_time")): \(tm)").font(.caption).foregroundColor(.secondary) }
            if let lvl = s["level"] as? String { Text("\(t("sig_level")): \(lvl)").font(.caption).foregroundColor(.secondary) }
            if let chain = s["chain_len"] as? Int ?? (s["chain"] as? [Any])?.count {
                let ok = s["chain_verified"] as? Bool ?? false
                Text(t("sig_chain", chain) + " · " + t(ok ? "sig_chain_ok" : "sig_chain_bad")).font(.caption).foregroundColor(.secondary)
            }
            if s["covers_whole_document"] as? Bool == false { Text(t("sig_partial")).font(.caption).foregroundColor(.orange) }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - stamping

struct WatermarkSheet: View {
    @ObservedObject var model: DocModel
    @State private var text = t("watermark_default")
    var body: some View {
        SheetScaffold(title: t("watermark"), action: t("apply"), actionDisabled: text.isEmpty, onAction: {
            let s = text
            model.mutate(page: nil, { d in _ = try d.addWatermark(text: s) }) { ok in if ok { model.flash(t("watermark_done")) } }
        }) {
            Form { TextField(t("watermark_text"), text: $text) }
        }
    }
}

struct HeaderFooterSheet: View {
    @ObservedObject var model: DocModel
    @State private var header = ""
    @State private var footer = t("footer_default")
    @State private var size = 9.0
    var body: some View {
        SheetScaffold(title: t("header_footer"), action: t("apply"), onAction: {
            let (h, f, s) = (header, footer, size)
            model.mutate(page: nil) { d in _ = try d.addHeaderFooter(header: h.isEmpty ? nil : h, footer: f.isEmpty ? nil : f, fontSize: s) }
        }) {
            Form {
                Section(footer: Text(t("header_footer_msg"))) {
                    TextField(t("header"), text: $header)
                    TextField(t("footer"), text: $footer)
                    Stepper("\(t("font_size")): \(Int(size))", value: $size, in: 6...24)
                }
            }
        }
    }
}

struct BatesSheet: View {
    @ObservedObject var model: DocModel
    @State private var prefix = "DOC"
    @State private var start = 1
    @State private var digits = 6
    var body: some View {
        SheetScaffold(title: t("bates"), action: t("apply"), onAction: {
            let (p, s, d) = (prefix, start, digits)
            model.mutate(page: nil) { doc in _ = try doc.addBates(prefix: p, start: UInt64(s), digits: UInt32(d)) }
        }) {
            Form {
                TextField(t("bates_prefix"), text: $prefix)
                Stepper("\(t("bates_start")): \(start)", value: $start, in: 0...999_999)
                Stepper("\(t("bates_digits")): \(digits)", value: $digits, in: 1...12)
            }
        }
    }
}

// MARK: - OCR

struct OcrSheet: View {
    @ObservedObject var model: DocModel
    @State private var current = false
    @State private var force = false
    @State private var result: String?
    @State private var text = ""

    var body: some View {
        SheetScaffold(title: t("ocr")) {
            Form {
                Section(footer: Text(t("ocr_help"))) {
                    Picker("", selection: $current) {
                        Text(t("ocr_all")).tag(false)
                        Text(t("ocr_current")).tag(true)
                    }
                    .pickerStyle(.segmented)
                    Toggle(t("ocr_force"), isOn: $force)
                    Button(t("ocr_run"), action: run).accessibilityIdentifier("ocrRun")
                }
                if let result {
                    Section {
                        Text(result).font(.subheadline.weight(.semibold))
                        if !text.isEmpty {
                            Text(text).font(.footnote).lineLimit(12)
                            Button(t("ocr_copy")) { UIPasteboard.general.string = text; model.flash(t("ocr_copied")) }
                        }
                    }
                }
            }
        }
    }

    func run() {
        var o: [String: Any] = ["engine": "builtin", "force": force]
        if current { o["pages"] = [model.currentPage] }
        let json = String(data: (try? JSONSerialization.data(withJSONObject: o)) ?? Data(), encoding: .utf8)
        // Recognition takes seconds per page: run on a private copy (opened with the session
        // password), then swap it in with undo. Modal: edits made meanwhile would be lost.
        model.background(t("ocr_working"), blocking: true) { copy -> (NexPdfDocument, String) in
            (copy, try copy.ocr(optionsJson: json))
        } done: { r in
            switch r {
            case .success(let (copy, report)):
                let o = NexPdf.json(report) as? [String: Any] ?? [:]
                let pages = o["pages"] as? Int ?? 0, words = o["words"] as? Int ?? 0, skipped = o["skipped"] as? Int ?? 0
                text = (o["text"] as? [Any])?.compactMap { ($0 as? String) ?? (($0 as? [String: Any])?["text"] as? String) }.joined(separator: "\n\n") ?? ""
                if pages == 0 && skipped > 0 {
                    result = t("ocr_nothing", skipped)
                } else {
                    result = t("ocr_done", words, pages)
                    Task { await model.replaceDocument(copy, pushUndo: true) }
                }
            case .failure(let e): model.report(e)
            }
        }
    }
}

// MARK: - measure

struct MeasureSheet: View {
    @ObservedObject var model: DocModel
    @AppStorage("measure_unit") private var unit = "mm"
    @State private var stored: [[String: Any]] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(title: t("measure")) {
            List {
                Section {
                    Row(icon: "ruler", title: t("measure_distance")) { start("distance") }
                    Row(icon: "square.dashed", title: t("measure_area")) { start("area") }
                    Picker(t("measure_unit"), selection: $unit) { ForEach(MeasureUnit.all, id: \.name) { Text($0.name).tag($0.name) } }
                }
                Section(t("measure_saved")) {
                    if stored.isEmpty { Text(t("measure_none")).foregroundColor(.secondary) }
                    ForEach(stored.indices, id: \.self) { i in
                        let m = stored[i]
                        HStack {
                            Image(systemName: (m["kind"] as? String) == "area" ? "square.dashed" : "ruler")
                            Text(m["text"] as? String ?? "")
                            Spacer()
                            Text(t("att_page", ((m["page"] as? Int) ?? 0) + 1)).font(.caption).foregroundColor(.secondary)
                        }
                    }
                    .onDelete { idx in
                        let targets = idx.compactMap { i -> (Int, Int, Int)? in
                            let m = stored[i]
                            guard let p = m["page"] as? Int, let num = m["num"] as? Int, let gen = m["gen"] as? Int else { return nil }
                            return (p, num, gen)
                        }
                        let page = Set(targets.map(\.0)).count == 1 ? targets.first?.0 : nil
                        model.mutate(page: page, { d in
                            for (p, num, gen) in targets { _ = try d.removeAnnotation(pageIndex: p, num: UInt32(num), generation: UInt16(gen)) }
                        }) { _ in load() }
                    }
                }
            }
            .onAppear(perform: load)
        }
    }

    func start(_ kind: String) {
        if model.mode == .viewer { model.mode = .annotations }
        model.annotTool = nil
        model.measureKind = kind
        model.flash(t(kind == "distance" ? "measure_hint_line" : "measure_hint_box"))
        dismiss()
    }

    func load() {
        model.read({ try $0.measurementsJson() }) { r in
            if case .success(let s) = r { stored = NexPdf.json(s) as? [[String: Any]] ?? [] }
        }
    }
}

// MARK: - background

struct BackgroundSheet: View {
    @ObservedObject var model: DocModel
    let host: ContentView
    @State private var currentOnly = false
    @Environment(\.dismiss) private var dismiss
    private let colours = [("bg_cream", "#FBF4E2"), ("bg_grey", "#EEEEEE"), ("bg_blue", "#E8F0FB"), ("bg_green", "#EAF5EA")]

    var pagesJson: String { currentOnly ? "[\(model.currentPage)]" : "[]" }
    var page: Int? { currentOnly ? model.currentPage : nil }

    var body: some View {
        SheetScaffold(title: t("background")) {
            List {
                Toggle(t("bg_current_only"), isOn: $currentOnly)
                ForEach(colours, id: \.0) { c in
                    Button {
                        let json = "{\"color\":\"\(c.1)\",\"pages\":\(pagesJson)}"
                        model.mutate(page: page, { d in _ = try d.setPageBackground(optionsJson: json, rgb: Data(), width: 0, height: 0) }) { ok in if ok { model.flash(t("bg_applied")) } }
                        dismiss()
                    } label: {
                        HStack { RoundedRectangle(cornerRadius: 4).fill(Color(hex: c.1)).frame(width: 26, height: 26).overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.gray.opacity(0.4))); Text(t(c.0)).foregroundColor(.primary) }
                    }
                }
                Row(icon: "photo", title: t("bg_image")) {
                    let pj = pagesJson, pg = page
                    host.pick(.backgroundImage) { url in
                        guard let data = try? Data(contentsOf: url), let img = UIImage(data: data), let px = rgbPixels(img, maxSide: 1400) else { model.flash(t("action_failed")); return }
                        let json = "{\"fit\":\"cover\",\"opacity\":1,\"pages\":\(pj)}"
                        model.mutate(page: pg, { d in _ = try d.setPageBackground(optionsJson: json, rgb: px.data, width: UInt32(px.w), height: UInt32(px.h)) }) { ok in if ok { model.flash(t("bg_applied")) } }
                    }
                }
                Row(icon: "xmark.circle", title: t("bg_remove"), tint: .red) {
                    let pj = pagesJson
                    model.mutate(page: page, { d in _ = try d.removePageBackground(pagesJson: pj) }) { ok in if ok { model.flash(t("bg_removed")) } }
                    dismiss()
                }
            }
        }
    }
}

// MARK: - forms data

struct FormsSheet: View {
    @ObservedObject var model: DocModel
    let host: ContentView
    @State private var fields: [[String: Any]] = []
    @State private var values: [String: String] = [:]

    var body: some View {
        SheetScaffold(title: t("fill_fields"), action: fields.isEmpty ? nil : t("apply"), onAction: apply) {
            Form {
                if fields.isEmpty { Text(t("no_fields")).foregroundColor(.secondary) }
                ForEach(fields.indices, id: \.self) { i in fieldRow(fields[i]) }
                Section(t("forms_data")) {
                    Row(icon: "square.and.arrow.up", title: t("export_fdf")) { exp(ext: "fdf") { [name = model.name] in try $0.exportFormFdf(pdfName: name) } }
                    Row(icon: "square.and.arrow.up", title: t("export_form_xfdf")) { exp(ext: "xfdf") { [name = model.name] in Data(try $0.exportFormXfdf(pdfName: name).utf8) } }
                    Row(icon: "square.and.arrow.up", title: t("export_json")) { exp(ext: "json") { Data(try $0.exportFormJson().utf8) } }
                    Row(icon: "square.and.arrow.down", title: t("import_form")) {
                        host.pick(.formData) { url in
                            guard let data = try? Data(contentsOf: url) else { return }
                            let ext = url.pathExtension.lowercased()
                            let s = String(decoding: data, as: UTF8.self)
                            let n = Box<Int32>(0)
                            model.mutate(page: nil, { d in
                                n.value = ext == "fdf" ? try d.importFormFdf(data: data) : ext == "json" ? try d.importFormJson(json: s) : try d.importFormXfdf(xfdf: s)
                            }) { ok in if ok { model.flash(t("form_imported").replacingOccurrences(of: "{n}", with: "\(n.value)")) } }
                        }
                    }
                }
            }
            .onAppear(perform: load)
        }
    }

    @ViewBuilder func fieldRow(_ f: [String: Any]) -> some View {
        let name = f["name"] as? String ?? ""
        let kind = (f["kind"] as? String ?? f["type"] as? String ?? "text").lowercased()
        let binding = Binding(get: { values[name] ?? "" }, set: { values[name] = $0 })
        if kind == "radio" {
            // A radio group takes the export value (on state) of the button to turn on, as on
            // the page and in the Android reader; "Off" clears it.
            let choices = Self.radioChoices(f)
            Picker(name, selection: binding) {
                Text("—").tag("Off")
                ForEach(choices, id: \.value) { Text($0.text).tag($0.value) }
            }
        } else if kind.contains("check") {
            Toggle(name, isOn: Binding(get: { values[name] == "true" }, set: { values[name] = $0 ? "true" : "false" }))
        } else if let options = Self.choiceOptions(f), !options.isEmpty {
            Picker(name, selection: binding) { ForEach(options, id: \.value) { Text($0.text).tag($0.value) } }
        } else if kind.contains("sig") {
            LabeledRow(name, t("signature"))
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.caption).foregroundColor(.secondary)
                TextField(name, text: binding).disabled(f["calculated"] as? Bool == true)
            }
        }
    }

    /// The buttons of a radio group: each widget's export value, labelled with the field's
    /// option text when the PDF gives one (`/Opt`), in widget order, without duplicates.
    static func radioChoices(_ f: [String: Any]) -> [FormOption] {
        let parsed = FormField(json: f)
        var seen = Set<String>(), out: [FormOption] = []
        for w in parsed?.widgets ?? [] {
            guard let on = w.onState, on != "Off", seen.insert(on).inserted else { continue }
            out.append(parsed?.options.first { $0.value == on } ?? FormOption(value: on, text: on))
        }
        return out
    }

    static func choiceOptions(_ f: [String: Any]) -> [FormOption]? {
        FormField(json: f)?.options
    }

    func load() {
        model.read({ try $0.formFieldsJson() }) { r in
            guard case .success(let s) = r else { return }
            let any = NexPdf.json(s)
            fields = (any as? [[String: Any]]) ?? ((any as? [String: Any])?["fields"] as? [[String: Any]]) ?? []
            for f in fields {
                if let n = f["name"] as? String { values[n] = Self.text(f) }
            }
        }
    }

    /// A field value as the row edits it: "true" / "false" for a check box, the on state or
    /// "Off" for a radio group, the first selected option of a choice field.
    static func text(_ f: [String: Any]) -> String {
        let v = f["value"]
        let kind = (f["kind"] as? String ?? "").lowercased()
        if let b = v as? Bool { return b ? "true" : "false" }
        if kind == "radio" { return (v as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Off" }
        return (v as? String) ?? ((v as? [Any])?.first as? String) ?? ""
    }

    func apply() {
        let originals = Dictionary(fields.compactMap { f in (f["name"] as? String).map { ($0, Self.text(f)) } }, uniquingKeysWith: { a, _ in a })
        let changed = values.filter { originals[$0.key] != $0.value }
        guard !changed.isEmpty else { return }
        // One step: if a field refuses its value, the fields set before it are put back too.
        model.mutate(page: nil) { d in
            for (k, v) in changed.sorted(by: { $0.key < $1.key }) { _ = try d.fillFormField(name: k, value: v) }
            _ = try? d.recalculateForms()
        }
    }

    func exp(ext: String, _ work: @escaping (NexPdfDocument) throws -> Data) {
        model.background(t("forms_data")) { d in try work(d) } done: { r in
            switch r {
            case .success(let data): host.share(data, name: model.baseName + "." + ext)
            case .failure(let e): model.report(e)
            }
        }
    }
}

// MARK: - reflow

struct ReflowSheet: View {
    let html: String
    @AppStorage("reflow.zoom") private var zoom = 100
    @AppStorage("reflow.night") private var night = false
    var body: some View {
        SheetScaffold(title: t("reflow")) {
            ReflowWeb(html: html, zoom: zoom, night: night)
                .ignoresSafeArea(edges: .bottom)
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button("A−") { zoom = max(70, zoom - 10) }
                        Button("A+") { zoom = min(220, zoom + 10) }
                        Button { night.toggle() } label: { Image(systemName: night ? "sun.max" : "moon") }
                    }
                }
        }
    }
}

struct ReflowWeb: UIViewRepresentable {
    let html: String
    let zoom: Int
    let night: Bool
    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.defaultWebpagePreferences.allowsContentJavaScript = false
        let v = WKWebView(frame: .zero, configuration: cfg)
        v.isOpaque = false
        return v
    }
    func updateUIView(_ v: WKWebView, context: Context) {
        let extra = "html{-webkit-text-size-adjust:\(zoom)%}" + (night ? "body{background:#151515!important;color:#e6e3dc!important}" : "")
        let page = "<!doctype html><html><head><meta charset=utf-8><meta name=viewport content='width=device-width, initial-scale=1'><style>\(REFLOW_CSS)\(extra)</style></head><body>\(html)</body></html>"
        if context.coordinator.last != page {
            context.coordinator.last = page
            v.loadHTMLString(page, baseURL: nil)
        }
    }
    func makeCoordinator() -> Holder { Holder() }
    final class Holder { var last = "" }
}

let REFLOW_CSS = "body{margin:0;background:#fbfaf7;color:#1d1d1f;font:18px/1.6 Georgia,'Times New Roman',serif}.nex-reflow{max-width:40em;margin:0 auto;padding:1.2em 1.1em 3em}.nex-reflow section+section{border-top:1px solid #ddd;margin-top:2em;padding-top:1em}.nex-reflow h1,.nex-reflow h2,.nex-reflow h3{font-family:-apple-system,Helvetica,Arial,sans-serif;line-height:1.25}.nex-reflow img{max-width:100%;height:auto}.nex-reflow figure{margin:1em 0}@media (prefers-color-scheme:dark){body{background:#151515;color:#e6e3dc}}"

// MARK: - text editing

let FAMILIES = ["Helvetica", "Times-Roman", "Courier"]

struct TextEditSheet: View {
    @ObservedObject var model: DocModel
    let page: Int
    let block: PdfBox
    let isNew: Bool
    @State private var text = ""
    @State private var size = 12.0
    @State private var color = Color.black
    @State private var family = "Helvetica"
    @State private var bold = false
    @State private var italic = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(title: isNew ? t("add_text") : (block.isImage ? t("image") : t("edit_text")), action: t("apply"), onAction: apply) {
            Form {
                if block.isImage {
                    Section { Text(t("image_size")); Text(String(format: "%.0f × %.0f pt", block.rect.width, block.rect.height)).foregroundColor(.secondary) }
                    Button(t("delete"), role: .destructive) {
                        model.mutate(page: page) { d in _ = try d.deleteContent(page: page, id: block.key) }
                        dismiss()
                    }
                } else {
                    Section(footer: Text(isNew ? "" : t("real_edit_hint"))) {
                        TextEditor(text: $text).frame(minHeight: 90).accessibilityIdentifier("textEditor")
                    }
                    Section(t("text_props")) {
                        Stepper("\(t("font_size")): \(Int(size))", value: $size, in: 5...96)
                        ColorPicker(t("color"), selection: $color, supportsOpacity: false)
                        Picker(t("font_family"), selection: $family) { ForEach(FAMILIES, id: \.self) { Text($0).tag($0) } }
                        Toggle(t("bold"), isOn: $bold)
                        Toggle(t("italic"), isOn: $italic)
                    }
                    if !isNew {
                        Button(t("delete"), role: .destructive) {
                            model.mutate(page: page) { d in _ = try d.deleteContent(page: page, id: block.key) }
                            dismiss()
                        }
                    }
                }
            }
            .onAppear {
                text = isNew ? "" : block.text
                size = block.size
                color = Color(hex: block.color)
                family = FAMILIES.first { block.family.lowercased().contains($0.prefix(4).lowercased()) } ?? "Helvetica"
                bold = block.bold
                italic = block.italic
            }
        }
    }

    func apply() {
        guard !block.isImage else { return }
        var o: [String: Any] = ["text": text]
        if isNew {
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            o["x"] = block.rect.minX
            o["y"] = block.rect.maxY - size
            o["size"] = size
            o["color"] = color.hexString
            o["family"] = family
            o["bold"] = bold
            o["italic"] = italic
        } else {
            if size != block.size { o["size"] = size }
            if color.hexString.uppercased() != block.color.uppercased() { o["color"] = color.hexString }
            let origFamily = FAMILIES.first { block.family.lowercased().contains($0.prefix(4).lowercased()) } ?? "Helvetica"
            if family != origFamily || bold != block.bold || italic != block.italic {
                o["family"] = family; o["bold"] = bold; o["italic"] = italic
            }
        }
        guard let json = (try? JSONSerialization.data(withJSONObject: o)).flatMap({ String(data: $0, encoding: .utf8) }) else { return }
        if isNew {
            model.mutate(page: page) { d in _ = try d.addPageText(page: page, json: json) }
        } else {
            model.mutate(page: page) { d in _ = try d.editText(page: page, id: block.key, changeJson: json) }
        }
    }
}

struct NoteSheet: View {
    @ObservedObject var model: DocModel
    let page: Int
    let rect: CGRect
    let existing: PdfBox?
    @State private var text = ""
    var body: some View {
        SheetScaffold(title: t("note_default"), action: t(existing == nil ? "place" : "sig_save"), onAction: save) {
            Form { TextEditor(text: $text).frame(minHeight: 140).accessibilityIdentifier("noteEditor") }
                .onAppear { text = existing?.text ?? "" }
        }
    }
    func save() {
        let s = text
        if let e = existing {
            let parts = e.key.split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2 else { return }
            model.mutate(page: page) { d in _ = try d.setAnnotationContents(num: UInt32(parts[0]), generation: UInt16(parts[1]), contents: s) }
            var b = e
            b.text = s
            model.selectedAnnot = (page, b)
        } else {
            let st = model.styles["Note"] ?? defaultStyle("Note")
            model.mutate(page: page) { d in
                _ = try d.addAnnotation(pageIndex: page, kind: "Text", colorHex: st.hex, opacity: 1, contents: s, llx: rect.minX, lly: rect.minY, urx: rect.maxX, ury: rect.maxY)
            }
        }
    }
}

struct FreeTextSheet: View {
    @ObservedObject var model: DocModel
    let page: Int
    let rect: CGRect
    let kind: String
    @State private var text = ""
    var body: some View {
        SheetScaffold(title: kind, action: t("place"), actionDisabled: text.trimmingCharacters(in: .whitespaces).isEmpty, onAction: {
            let st = model.styles[kind] ?? defaultStyle(kind)
            let s = text
            model.mutate(page: page) { d in
                _ = try d.addAnnotation(pageIndex: page, kind: kind, colorHex: st.hex, opacity: st.opacity, contents: s, llx: rect.minX, lly: rect.minY, urx: rect.maxX, ury: rect.maxY)
            }
        }) {
            Form { TextField(t("new_text"), text: $text) }
        }
    }
}

struct StyleSheet: View {
    @ObservedObject var model: DocModel
    var ui: NexUI { model.ui }
    var tool: String { model.annotTool ?? "Ink" }
    var style: Binding<ToolStyle> {
        Binding(get: { model.styles[tool] ?? defaultStyle(tool) }, set: { model.styles[tool] = $0 })
    }
    var body: some View {
        SheetScaffold(title: t("style")) {
            Form {
                if !ui.palette.isEmpty {
                    HStack(spacing: 12) {
                        ForEach(Array(ui.palette.enumerated()), id: \.offset) { _, c in
                            Circle().fill(c).frame(width: 28, height: 28)
                                .overlay(Circle().stroke(Color.primary.opacity(0.25)))
                                .onTapGesture { style.wrappedValue.color = c }
                                .accessibilityLabel(c.hexString)
                        }
                    }
                }
                if tool == "Stamp" && !ui.stamps.isEmpty {
                    Picker(t("Stamp"), selection: Binding(get: { model.stampLabel ?? ui.stamps[0] }, set: { model.stampLabel = $0 })) {
                        ForEach(ui.stamps, id: \.self) { Text($0).tag($0) }
                    }
                }
                ColorPicker(t("color"), selection: style.color, supportsOpacity: false)
                VStack(alignment: .leading) {
                    Text("\(t("opacity")): \(Int(style.wrappedValue.opacity * 100))%")
                    Slider(value: style.opacity, in: 0.1...1)
                }
                VStack(alignment: .leading) {
                    Text("\(t("thickness")): \(String(format: "%.1f", style.wrappedValue.width))")
                    Slider(value: style.width, in: 0.5...20)
                }
            }
        }
    }
}

#endif
