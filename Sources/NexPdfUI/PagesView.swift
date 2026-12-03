#if os(iOS)
@_spi(UI) import NexPdf
import SwiftUI
import UIKit

/// What a gesture on a page produced, in PDF coordinates (origin bottom-left).
enum PageGesture {
    case tap(page: Int, point: CGPoint)
    case box(page: Int, rect: CGRect, isTap: Bool)
    case line(page: Int, from: CGPoint, to: CGPoint)
    case ink(page: Int, points: [CGPoint])
    case moved(page: Int, box: PdfBox, dx: Double, dy: Double)
}

/// The pages: a zoomable scroll view of page views, rendered lazily. With a drawing tool active,
/// one finger draws and two fingers scroll.
struct PagesView: UIViewRepresentable {
    @ObservedObject var model: DocModel
    var onGesture: (PageGesture) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIScrollView {
        let sv = PagesScrollView()
        let c = context.coordinator
        sv.onLayout = { [weak c] in
            guard let c, let sv = c.scroll, sv.bounds.width != c.laidOutWidth else { return }
            c.layout()
            c.loadVisible()
        }
        sv.backgroundColor = UIColor(white: 0.93, alpha: 1)
        sv.minimumZoomScale = 1
        sv.maximumZoomScale = 5
        sv.delegate = context.coordinator
        sv.alwaysBounceVertical = true
        sv.keyboardDismissMode = .interactive
        let content = UIView()
        sv.addSubview(content)
        context.coordinator.scroll = sv
        context.coordinator.content = content
        return sv
    }

    func updateUIView(_ sv: UIScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.sync()
    }

    /// The pages are gone (reader closed, document view replaced): drop every queued render.
    static func dismantleUIView(_ sv: UIScrollView, coordinator: Coordinator) {
        coordinator.pages.forEach { $0.unload() }
        coordinator.model.cancelRenders()
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        var parent: PagesView
        weak var scroll: UIScrollView?
        weak var content: UIView?
        var pages: [PageView] = []
        var laidOutWidth: CGFloat = 0
        var geometryKey = ""

        init(_ p: PagesView) {
            parent = p
            super.init()
            let nc = NotificationCenter.default
            nc.addObserver(self, selector: #selector(keyboardChanged(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
            nc.addObserver(self, selector: #selector(keyboardChanged(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        }

        var model: DocModel { parent.model }

        /// Keeps the content above the keyboard while a form field is edited on the page.
        @objc func keyboardChanged(_ n: Notification) {
            guard let sv = scroll, let window = sv.window else { return }
            var inset: CGFloat = 0
            if n.name != UIResponder.keyboardWillHideNotification, let end = (n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue {
                let mine = sv.convert(sv.bounds, to: window)
                inset = max(0, mine.maxY - end.minY)
            }
            sv.contentInset.bottom = inset
            sv.verticalScrollIndicatorInsets.bottom = inset
            if inset == 0 { pendingReveal = nil }
            if inset > 0, let pending = pendingReveal {
                pendingReveal = nil
                DispatchQueue.main.async { self.reveal(page: pending.0, rect: pending.1) }
            }
        }

        /// A form field box waiting for the keyboard before it is scrolled into view.
        private var pendingReveal: (Int, CGRect)?

        /// Scrolls a box of page `page` (page-view coordinates) into the visible area.
        func reveal(page: Int, rect: CGRect) {
            guard let sv = scroll, page < pages.count else { return }
            if sv.contentInset.bottom == 0 { pendingReveal = (page, rect) }
            let r = pages[page].convert(rect, to: sv).insetBy(dx: -16, dy: -24)
            let visible = CGRect(x: sv.contentOffset.x, y: sv.contentOffset.y, width: sv.bounds.width,
                                 height: sv.bounds.height - sv.contentInset.bottom)
            if !visible.contains(r) { sv.scrollRectToVisible(r, animated: true) }
        }

        func sync() {
            guard let sv = scroll, let content else { return }
            let key = model.pageSizes.map { "\($0.width)x\($0.height)" }.joined(separator: ",")
            if key != geometryKey {
                geometryKey = key
                pages.forEach { $0.unload(); $0.removeFromSuperview() }
                pages = model.pageSizes.indices.map { i in
                    let v = PageView(index: i, coordinator: self)
                    content.addSubview(v)
                    return v
                }
                laidOutWidth = 0
            }
            if sv.bounds.width != laidOutWidth { layout() }
            sv.panGestureRecognizer.minimumNumberOfTouches = model.interactive || model.annotTool == "Select" && model.selectedAnnot != nil ? 2 : 1
            for v in pages { v.refresh() }
            loadVisible()
            if let req = model.scrollRequest {
                DispatchQueue.main.async { self.model.scrollRequest = nil }
                scrollTo(page: req)
            }
        }

        func layout() {
            guard let sv = scroll, let content else { return }
            let w = sv.bounds.width
            guard w > 0 else { return }
            laidOutWidth = w
            let pageW = w - 16
            var y: CGFloat = 8
            for (i, v) in pages.enumerated() {
                let s = model.pageSizes[safe: i] ?? CGSize(width: 612, height: 792)
                let h = pageW * s.height / max(1, s.width)
                v.frame = CGRect(x: 8, y: y, width: pageW, height: h)
                y += h + 10
            }
            content.frame = CGRect(x: 0, y: 0, width: w, height: y)
            sv.contentSize = CGSize(width: w * sv.zoomScale, height: y * sv.zoomScale)
        }

        /// Double tap: 1× ↔ 2.5×, centred on `point` (content-view coordinates).
        func toggleZoom(at point: CGPoint) {
            guard let sv = scroll else { return }
            if sv.zoomScale > 1.2 {
                sv.setZoomScale(1, animated: true)
            } else {
                let s: CGFloat = 2.5
                let size = CGSize(width: sv.bounds.width / s, height: sv.bounds.height / s)
                sv.zoom(to: CGRect(origin: CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2), size: size), animated: true)
            }
        }

        /// Double tap zooms unless a tool or a selection takes taps on the page.
        var doubleTapEnabled: Bool {
            !(model.interactive || (model.mode == .content && model.contentTool == "edit") || (model.mode == .annotations && model.annotTool == "Select"))
        }

        func scrollTo(page: Int) {
            guard let sv = scroll, page < pages.count else { return }
            let f = pages[page].frame
            sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: max(0, min(f.minY * sv.zoomScale - 8, sv.contentSize.height - sv.bounds.height))), animated: true)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { content }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            loadVisible()
            // Sharp form editors at the new zoom (the zoom only scales their pixels).
            for v in pages { v.setOverlayScale(scale) }
        }

        func scrollViewDidScroll(_ sv: UIScrollView) {
            loadVisible()
            let center = (sv.contentOffset.y + sv.bounds.height / 2) / sv.zoomScale
            if let i = pages.firstIndex(where: { $0.frame.minY <= center && $0.frame.maxY + 10 >= center }), i != model.currentPage {
                model.currentPage = i
            }
        }

        func loadVisible() {
            guard let sv = scroll else { return }
            let z = sv.zoomScale
            let top = sv.contentOffset.y / z, bottom = (sv.contentOffset.y + sv.bounds.height) / z
            let span = bottom - top
            for v in pages {
                let near = v.frame.maxY >= top - span && v.frame.minY <= bottom + span
                if near { v.load(scale: z) } else if v.frame.maxY < top - 3 * span || v.frame.minY > bottom + 3 * span { v.unload() }
            }
        }
    }
}

/// Reports its own layout passes, so pages are laid out once the real width is known.
final class PagesScrollView: UIScrollView {
    var onLayout: (() -> Void)?
    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

/// One page: the rendered image plus an overlay for search hits, editable blocks, selection and
/// the gesture in progress.
@MainActor
final class PageView: UIView {
    let index: Int
    private weak var doubleTap: UITapGestureRecognizer?
    unowned let coordinator: PagesView.Coordinator
    private let imageView = UIImageView()
    private let overlay = CAShapeLayer()
    private let hitsLayer = CAShapeLayer()
    private let blocksLayer = CAShapeLayer()
    private let selectLayer = CAShapeLayer()
    private var loadedKey: NSString?
    /// The render on its way (cancelled when the page scrolls far away or is replaced).
    private var ticket: NexPdfTicket?
    private var start: CGPoint?
    private var inkPoints: [CGPoint] = []
    private var movingBox: PdfBox?
    private var moveOffset: CGPoint = .zero
    /// Form fields filled on the page (SwiftUI, created when the page first shows a field).
    private let formContainer = FormOverlayContainer()
    private var formHost: UIHostingController<PageFormOverlay>?
    private var overlayScale: CGFloat = 1

    init(index: Int, coordinator: PagesView.Coordinator) {
        self.index = index
        self.coordinator = coordinator
        super.init(frame: .zero)
        backgroundColor = .white
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.12
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 0, height: 1)
        imageView.contentMode = .scaleToFill
        addSubview(imageView)
        for l in [hitsLayer, blocksLayer, selectLayer, overlay] { layer.addSublayer(l) }
        formContainer.backgroundColor = .clear
        formContainer.isHidden = true
        addSubview(formContainer)
        hitsLayer.fillColor = UIColor(red: 1, green: 0.83, blue: 0.2, alpha: 0.35).cgColor
        blocksLayer.fillColor = UIColor.clear.cgColor
        blocksLayer.strokeColor = UIColor.systemBlue.cgColor
        blocksLayer.lineDashPattern = [4, 3]
        blocksLayer.lineWidth = 1
        selectLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.08).cgColor
        selectLayer.strokeColor = UIColor.systemBlue.cgColor
        selectLayer.lineWidth = 1.5
        overlay.fillColor = UIColor.systemBlue.withAlphaComponent(0.12).cgColor
        overlay.strokeColor = UIColor.systemBlue.cgColor
        overlay.lineWidth = 2
        overlay.lineCap = .round
        overlay.lineJoin = .round
        isMultipleTouchEnabled = false
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(onDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = self
        addGestureRecognizer(doubleTap)
        self.doubleTap = doubleTap
        let tap = UITapGestureRecognizer(target: self, action: #selector(onTap(_:)))
        tap.delegate = self
        // A disabled double tap (editing tools) counts as failed, so single taps are not delayed.
        tap.require(toFail: doubleTap)
        addGestureRecognizer(tap)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(onPan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        addGestureRecognizer(pan)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var model: DocModel { coordinator.model }
    private var pageSize: CGSize { geometry.size }
    private var geometry: PageGeometry { model.geometry(index) }
    /// View units per display point.
    private var k: CGFloat { bounds.width / max(1, pageSize.width) }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds
        for l in [hitsLayer, blocksLayer, selectLayer, overlay] { l.frame = bounds }
        formContainer.frame = bounds
        formHost?.view.frame = formContainer.bounds
        refresh()
    }

    // MARK: form fields

    /// Shows the in-place form editors when the page has fields and filling is on.
    private func refreshForms() {
        let widgets = model.formFillingEnabled ? model.formWidgets(on: index) : []
        guard !widgets.isEmpty, bounds.width > 0 else {
            if !formContainer.isHidden {
                // Commits a field being edited (its editor loses focus), outside this update.
                let c = formContainer
                DispatchQueue.main.async { c.endEditing(true) }
                formContainer.isHidden = true
            }
            formContainer.activeRects = []
            return
        }
        if formHost == nil {
            let c = coordinator, page = index
            let host = UIHostingController(rootView: PageFormOverlay(model: model, page: index) { [weak c] r in
                c?.reveal(page: page, rect: r)
            })
            host.view.backgroundColor = .clear
            host.view.frame = formContainer.bounds
            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            formContainer.addSubview(host.view)
            formHost = host
            setOverlayScale(coordinator.scroll?.zoomScale ?? 1)
        }
        formContainer.isHidden = false
        formContainer.activeRects = widgets.map { toView($0.widget.rect) }
        if overlayScale > 1 { setOverlayScale(overlayScale) }
    }

    /// Renders the editors at the zoom's resolution so text stays sharp when zoomed in.
    func setOverlayScale(_ zoom: CGFloat) {
        overlayScale = zoom
        guard let v = formHost?.view else { return }
        let s = UIScreen.main.scale * min(max(1, zoom), 5)
        func apply(_ view: UIView) {
            view.contentScaleFactor = s
            view.layer.contentsScale = s
            view.subviews.forEach(apply)
        }
        apply(v)
    }

    func endFormEditing() {
        if !formContainer.isHidden { formContainer.endEditing(true) }
    }

    private func touchInForm(_ g: UIGestureRecognizer) -> Bool {
        !formContainer.isHidden && formContainer.point(inside: g.location(in: formContainer), with: nil)
    }

    // MARK: coordinates

    // All through the page's display matrix (crop box, /Rotate, /UserUnit): see PageGeometry.
    func toPdf(_ p: CGPoint) -> CGPoint { geometry.toPdf(p, k) }

    func toView(_ r: CGRect) -> CGRect { geometry.rectToView(r, k) }

    // MARK: rendering

    func load(scale: CGFloat) {
        guard bounds.width > 0 else { return }
        let px = Int((bounds.width * UIScreen.main.scale * min(scale, 3)).rounded(.up) / 64) * 64 + 64
        let key = model.renderKey(index, px)
        if loadedKey == key { return }
        loadedKey = key
        // A newer size or version supersedes the render still waiting.
        ticket?.cancel()
        ticket = model.render(page: index, widthPx: px) { [weak self] img in
            guard let self, self.loadedKey == key, let img else { return }
            self.imageView.image = img
        }
    }

    func unload() {
        ticket?.cancel()
        ticket = nil
        imageView.image = nil
        loadedKey = nil
    }

    func refresh() {
        doubleTap?.isEnabled = coordinator.doubleTapEnabled
        // Re-render after edits (a new page version changes the key).
        if loadedKey != nil, let z = coordinator.scroll?.zoomScale {
            let px = Int((bounds.width * UIScreen.main.scale * min(z, 3)).rounded(.up) / 64) * 64 + 64
            if model.renderKey(index, px) != loadedKey { load(scale: z) }
        }
        imageView.layer.filters = nil
        imageView.layer.compositingFilter = nil
        if model.night {
            // Inverted with the hues kept, like the Android night mode.
            imageView.layer.filters = [CIFilter(name: "CIColorInvert") as Any, CIFilter(name: "CIHueAdjust", parameters: ["inputAngle": Double.pi]) as Any].compactMap { $0 }
            backgroundColor = UIColor(white: 0.12, alpha: 1)
        } else {
            backgroundColor = .white
        }
        let hits = UIBezierPath()
        for (i, h) in model.searchHits.enumerated() where h.page == index {
            let r = toView(h.box.rect).insetBy(dx: -1, dy: -1)
            hits.append(UIBezierPath(rect: r))
            if i == model.hitIndex {
                let ring = UIBezierPath(roundedRect: r.insetBy(dx: -2, dy: -2), cornerRadius: 2)
                hits.append(ring)
            }
        }
        hitsLayer.path = hits.cgPath
        let blocks = UIBezierPath()
        for b in model.contentBlocks[index] ?? [] { blocks.append(UIBezierPath(rect: toView(b.rect).insetBy(dx: -3, dy: -2))) }
        for b in model.annotBoxes[index] ?? [] { blocks.append(UIBezierPath(rect: toView(b.rect).insetBy(dx: -2, dy: -2))) }
        blocksLayer.path = blocks.cgPath
        if let sel = model.selectedAnnot, sel.page == index {
            var r = toView(sel.box.rect).insetBy(dx: -4, dy: -4)
            if movingBox != nil { r = r.offsetBy(dx: moveOffset.x, dy: moveOffset.y) }
            selectLayer.path = UIBezierPath(roundedRect: r, cornerRadius: 3).cgPath
        } else {
            selectLayer.path = nil
        }
        refreshForms()
    }

    // MARK: gestures

    private func hitBox(_ p: CGPoint, in boxes: [PdfBox]) -> PdfBox? {
        boxes.reversed().first { toView($0.rect).insetBy(dx: -8, dy: -8).contains(p) }
    }

    @objc private func onDoubleTap(_ g: UITapGestureRecognizer) {
        guard let content = superview else { return }
        coordinator.toggleZoom(at: g.location(in: content))
    }

    @objc private func onTap(_ g: UITapGestureRecognizer) {
        // A tap beside the field being edited ends the edit (and commits it).
        if model.formFillingEnabled { coordinator.pages.forEach { $0.endFormEditing() } }
        let p = g.location(in: self)
        let pdf = toPdf(p)
        if model.mode == .content && model.contentTool == "edit", let b = hitBox(p, in: model.contentBlocks[index] ?? []) {
            coordinator.parent.onGesture(.box(page: index, rect: b.rect, isTap: true))
            NotificationCenter.default.post(name: .nexContentTapped, object: (index, b))
            return
        }
        if model.mode == .annotations && model.annotTool == "Select" {
            let b = hitBox(p, in: model.annotBoxes[index] ?? [])
            model.selectedAnnot = b.map { (index, $0) }
            return
        }
        if model.interactive {
            coordinator.parent.onGesture(.box(page: index, rect: CGRect(origin: pdf, size: .zero), isTap: true))
            return
        }
        coordinator.parent.onGesture(.tap(page: index, point: pdf))
    }

    @objc private func onPan(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            start = p
            inkPoints = [p]
            if model.mode == .annotations, model.annotTool == "Select", let sel = model.selectedAnnot, sel.page == index,
               toView(sel.box.rect).insetBy(dx: -12, dy: -12).contains(p) {
                movingBox = sel.box
                moveOffset = .zero
            } else if model.mode == .content, model.contentTool == "edit", let b = hitBox(p, in: model.contentBlocks[index] ?? []) {
                movingBox = b
                moveOffset = .zero
                model.selectedAnnot = (index, b)
            }
        case .changed:
            guard let s = start else { return }
            if movingBox != nil {
                moveOffset = CGPoint(x: p.x - s.x, y: p.y - s.y)
                refresh()
                return
            }
            if model.inkMode {
                inkPoints.append(p)
                let path = UIBezierPath()
                path.move(to: inkPoints[0])
                inkPoints.dropFirst().forEach { path.addLine(to: $0) }
                let st = model.styles[model.annotTool ?? "Ink"]
                overlay.fillColor = UIColor.clear.cgColor
                overlay.strokeColor = UIColor(st?.color ?? .blue).withAlphaComponent(st?.opacity ?? 1).cgColor
                overlay.lineWidth = CGFloat(st?.width ?? 2) * k * geometry.userUnit
                overlay.path = path.cgPath
            } else if model.lineMode {
                let path = UIBezierPath()
                path.move(to: s)
                path.addLine(to: p)
                overlay.fillColor = UIColor.clear.cgColor
                overlay.strokeColor = UIColor.systemBlue.cgColor
                overlay.lineWidth = 2
                overlay.path = path.cgPath
            } else {
                overlay.fillColor = UIColor.systemBlue.withAlphaComponent(0.12).cgColor
                overlay.strokeColor = UIColor.systemBlue.cgColor
                overlay.lineWidth = 1.5
                overlay.path = UIBezierPath(rect: CGRect(x: min(s.x, p.x), y: min(s.y, p.y), width: abs(p.x - s.x), height: abs(p.y - s.y))).cgPath
            }
        case .ended:
            defer { overlay.path = nil; start = nil; inkPoints = []; movingBox = nil; moveOffset = .zero }
            guard let s = start else { return }
            if let box = movingBox {
                let d = geometry.deltaToPdf(p.x - s.x, p.y - s.y, k)
                let dx = Double(d.x), dy = Double(d.y)
                if abs(dx) > 1 || abs(dy) > 1 { coordinator.parent.onGesture(.moved(page: index, box: box, dx: dx, dy: dy)) }
                return
            }
            if model.inkMode {
                if inkPoints.count >= 2 { coordinator.parent.onGesture(.ink(page: index, points: inkPoints.map(toPdf))) }
            } else if model.lineMode {
                coordinator.parent.onGesture(.line(page: index, from: toPdf(s), to: toPdf(p)))
            } else {
                let r = geometry.rectToPdf(CGRect(x: min(s.x, p.x), y: min(s.y, p.y), width: abs(p.x - s.x), height: abs(p.y - s.y)), k)
                coordinator.parent.onGesture(.box(page: index, rect: r, isTap: r.width < 4 && r.height < 4))
            }
        case .cancelled, .failed:
            overlay.path = nil
            start = nil
            movingBox = nil
            refresh()
        default: break
        }
    }
}

extension PageView: UIGestureRecognizerDelegate {
    /// Touches on a form field belong to its editor, not to the page's tools.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !touchInForm(g)
    }

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g is UIPanGestureRecognizer else { return true }
        let p = g.location(in: self)
        if model.mode == .annotations, model.annotTool == "Select", let sel = model.selectedAnnot, sel.page == index {
            return toView(sel.box.rect).insetBy(dx: -12, dy: -12).contains(p)
        }
        if model.mode == .content, model.contentTool == "edit" {
            return hitBox(p, in: model.contentBlocks[index] ?? []) != nil
        }
        return model.interactive
    }
}

extension Notification.Name {
    static let nexContentTapped = Notification.Name("nexContentTapped")
}

#endif
