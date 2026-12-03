#if os(iOS)
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Signature colours: black, blue, indigo.
let SIG_COLOURS = ["#1D1B18", "#2557D6", "#3F3AB8"]
/// Handwriting-style fonts that ship with iOS (the ones missing on a device are skipped).
let SIG_FONTS = ["SnellRoundhand-Bold", "BradleyHandITCTT-Bold", "Noteworthy-Bold", "SavoyeLetPlain"]
    .filter { UIFont(name: $0, size: 12) != nil }

/// A signature picture: RGBA pixels (not premultiplied), transparent around the signature.
struct SignaturePixels {
    var rgba: Data
    var width: Int
    var height: Int

    var image: UIImage? {
        guard let provider = CGDataProvider(data: rgba as CFData),
              let cg = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// `img` as RGBA pixels cropped to what is drawn on it (alpha), with a small margin.
    /// `knockOutWhite` makes a white paper background transparent (photos and scans).
    init?(_ img: UIImage, maxSide: CGFloat = 1200, knockOutWhite: Bool = false) {
        guard let px = rgbaPixels(img.upright, maxSide: maxSide) else { return nil }
        var buf = [UInt8](px.data)
        let w = px.w, h = px.h
        if knockOutWhite {
            for i in stride(from: 0, to: buf.count, by: 4) {
                let l = (Int(buf[i]) + Int(buf[i + 1]) + Int(buf[i + 2])) / 3
                // Soft edge between 190 (kept) and 235 (gone).
                let keep = l <= 190 ? 255 : l >= 235 ? 0 : (235 - l) * 255 / 45
                buf[i + 3] = UInt8(min(Int(buf[i + 3]), keep))
            }
        }
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            let row = y * w * 4
            for x in 0..<w where buf[row + x * 4 + 3] > 8 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        let pad = 4
        minX = max(0, minX - pad); minY = max(0, minY - pad)
        maxX = min(w - 1, maxX + pad); maxY = min(h - 1, maxY + pad)
        let cw = maxX - minX + 1, ch = maxY - minY + 1
        var out = [UInt8](repeating: 0, count: cw * ch * 4)
        for y in 0..<ch {
            let src = ((minY + y) * w + minX) * 4
            out.replaceSubrange(y * cw * 4..<(y + 1) * cw * 4, with: buf[src..<src + cw * 4])
        }
        // Fully transparent pixels carry no colour (keeps the edges clean when scaled).
        for i in stride(from: 0, to: out.count, by: 4) where out[i + 3] == 0 {
            out[i] = 0; out[i + 1] = 0; out[i + 2] = 0
        }
        rgba = Data(out)
        width = cw
        height = ch
    }
}

extension UIImage {
    /// The picture with its EXIF orientation applied (camera photos), alpha kept.
    var upright: UIImage {
        guard imageOrientation != .up else { return self }
        let f = UIGraphicsImageRendererFormat()
        f.scale = scale
        f.opaque = false
        return UIGraphicsImageRenderer(size: size, format: f).image { _ in draw(in: CGRect(origin: .zero, size: size)) }
    }
}

/// "Add signature" for a signature field, as in Nutrient's viewer: Draw, Image or Type, then
/// Done hands over the picture (trimmed, transparent background). Nothing is signed digitally.
struct AddSignatureSheet: View {
    var onDone: (SignaturePixels) -> Void

    enum Tab: String, CaseIterable, Identifiable {
        case draw, image, type
        var id: String { rawValue }
        var title: String { t("sig_tab_" + rawValue) }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var tab = Tab.draw
    @State private var colour = SIG_COLOURS[0]
    // Draw
    @State private var strokes: [[CGPoint]] = []
    @State private var current: [CGPoint] = []
    @State private var canvas = CGSize(width: 320, height: 220)
    // Image
    @State private var picked: UIImage?
    @State private var removeWhite = true
    @State private var preview: SignaturePixels?
    @State private var importing = false
    // Type
    @State private var typed = ""
    @State private var font = SIG_FONTS.first ?? ""

    private let lineWidth: CGFloat = 3.5

    var body: some View {
        NavigationView {
            VStack(spacing: 16) {
                Picker("", selection: $tab) {
                    ForEach(Tab.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("signatureTabs")
                switch tab {
                case .draw: drawTab
                case .image: imageTab
                case .type: typeTab
                }
                Spacer(minLength: 0)
            }
            .padding()
            .navigationTitle(t("sig_add"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(t("cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(t("done")) { finish() }.disabled(!ready).accessibilityIdentifier("signatureDone")
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.image]) { result in
                guard case .success(let url) = result else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let d = try? Data(contentsOf: url), let img = UIImage(data: d) { pick(img) }
            }
        }
        .navigationViewStyle(.stack)
    }

    private var ready: Bool {
        switch tab {
        case .draw: return !strokes.isEmpty
        case .image: return preview != nil
        case .type: return !typed.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    // MARK: tabs

    private var drawTab: some View {
        VStack(spacing: 14) {
            GeometryReader { g in
                ZStack(alignment: .bottomLeading) {
                    RoundedRectangle(cornerRadius: 10).fill(Color.white)
                    RoundedRectangle(cornerRadius: 10).stroke(Color.gray.opacity(0.35))
                    Rectangle().fill(Color.gray.opacity(0.4)).frame(height: 1).padding(.horizontal, 24).padding(.bottom, 44)
                    if strokes.isEmpty && current.isEmpty {
                        Text(t("sig_here")).font(.caption).foregroundColor(.gray).padding(.leading, 26).padding(.bottom, 24)
                    }
                    strokePath.stroke(Color(hex: colour), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { v in
                        current.append(CGPoint(x: min(max(0, v.location.x), g.size.width), y: min(max(0, v.location.y), g.size.height)))
                    }
                    .onEnded { _ in
                        if current.count == 1, let p = current.first { current.append(CGPoint(x: p.x + 0.5, y: p.y + 0.5)) }
                        strokes.append(current)
                        current = []
                    })
                .onAppear { canvas = g.size }
                .onChange(of: g.size) { canvas = $0 }
            }
            .frame(height: 220)
            .accessibilityIdentifier("signatureCanvas")
            HStack(spacing: 16) {
                swatches
                Spacer()
                Button(t("sig_clear")) { strokes = []; current = [] }.disabled(strokes.isEmpty)
            }
        }
    }

    private var imageTab: some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Color.white)
                RoundedRectangle(cornerRadius: 10).stroke(Color.gray.opacity(0.35))
                if let img = preview?.image {
                    Image(uiImage: img).resizable().scaledToFit().padding(12)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "photo").font(.system(size: 34)).foregroundColor(.gray)
                        Text(t("sig_pick_image")).font(.footnote).foregroundColor(.secondary).multilineTextAlignment(.center)
                    }
                    .padding()
                }
            }
            .frame(height: 220)
            HStack(spacing: 12) {
                if #available(iOS 16, *) {
                    SignaturePhotoPicker { pick($0) }.buttonStyle(.bordered)
                }
                Button { importing = true } label: { Label(t("sig_choose_file"), systemImage: "folder") }
                    .buttonStyle(.bordered)
            }
            Toggle(t("sig_remove_white"), isOn: $removeWhite)
                .onChange(of: removeWhite) { _ in process() }
        }
    }

    private var typeTab: some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Color.white)
                RoundedRectangle(cornerRadius: 10).stroke(Color.gray.opacity(0.35))
                Text(typed.isEmpty ? t("sig_type_hint") : typed)
                    .font(.custom(font, size: 46))
                    .foregroundColor(typed.isEmpty ? Color.gray.opacity(0.5) : Color(hex: colour))
                    .lineLimit(1)
                    .minimumScaleFactor(0.3)
                    .padding(.horizontal, 16)
            }
            .frame(height: 140)
            TextField(t("sig_type_hint"), text: $typed)
                .textFieldStyle(.roundedBorder)
                .textContentType(.name)
                .autocorrectionDisabled()
                .accessibilityIdentifier("signatureTypeField")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(SIG_FONTS, id: \.self) { f in
                        Button { font = f } label: {
                            Text(typed.isEmpty ? "Signature" : typed)
                                .font(.custom(f, size: 22)).lineLimit(1)
                                .foregroundColor(Color(hex: colour))
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(RoundedRectangle(cornerRadius: 8).stroke(f == font ? Color.accentColor : Color.gray.opacity(0.3), lineWidth: f == font ? 2 : 1))
                        }
                    }
                }
                .padding(2)
            }
            HStack { swatches; Spacer() }
        }
    }

    private var swatches: some View {
        HStack(spacing: 16) {
            ForEach(SIG_COLOURS, id: \.self) { c in
                Circle().fill(Color(hex: c)).frame(width: 28, height: 28)
                    .overlay(Circle().stroke(Color.accentColor, lineWidth: c == colour ? 3 : 0).padding(-4))
                    .onTapGesture { colour = c }
                    .accessibilityAddTraits(c == colour ? [.isButton, .isSelected] : .isButton)
            }
        }
    }

    private var strokePath: Path {
        Path { p in
            for st in strokes + [current] where !st.isEmpty {
                p.move(to: st[0])
                st.dropFirst().forEach { p.addLine(to: $0) }
            }
        }
    }

    // MARK: result

    private func pick(_ img: UIImage) {
        picked = img
        process()
    }

    private func process() {
        preview = picked.flatMap { SignaturePixels($0, knockOutWhite: removeWhite) }
    }

    private func finish() {
        let px: SignaturePixels?
        switch tab {
        case .draw: px = SignaturePixels(renderDrawing(), maxSide: 1400)
        case .image: px = preview
        case .type: px = renderTyped().flatMap { SignaturePixels($0, maxSide: 1400) }
        }
        guard let px else { return }
        onDone(px)
        dismiss()
    }

    private func renderDrawing() -> UIImage {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 3
        f.opaque = false
        let path = strokePath
        let colour = UIColor(hex: self.colour)
        return UIGraphicsImageRenderer(size: canvas, format: f).image { ctx in
            let c = ctx.cgContext
            c.setStrokeColor(colour.cgColor)
            c.setLineWidth(lineWidth)
            c.setLineCap(.round)
            c.setLineJoin(.round)
            c.addPath(path.cgPath)
            c.strokePath()
        }
    }

    private func renderTyped() -> UIImage? {
        let text = typed.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        let uiFont = UIFont(name: font, size: 96) ?? UIFont.italicSystemFont(ofSize: 96)
        let s = NSAttributedString(string: text, attributes: [.font: uiFont, .foregroundColor: UIColor(hex: colour)])
        let b = s.boundingRect(with: CGSize(width: 10_000, height: 1000), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        // Script fonts draw outside their advance box: leave room on every side.
        let pad: CGFloat = 48
        let size = CGSize(width: ceil(b.width) + 2 * pad, height: ceil(b.height) + 2 * pad)
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = false
        return UIGraphicsImageRenderer(size: size, format: f).image { _ in s.draw(at: CGPoint(x: pad, y: pad)) }
    }
}

@available(iOS 16, *)
struct SignaturePhotoPicker: View {
    var onPick: (UIImage) -> Void
    @State private var item: PhotosPickerItem?

    var body: some View {
        PhotosPicker(selection: $item, matching: .images) {
            Label(t("sig_choose_photo"), systemImage: "photo.on.rectangle")
        }
        .onChange(of: item) { it in
            guard let it else { return }
            Task {
                let data = try? await it.loadTransferable(type: Data.self)
                await MainActor.run {
                    if let data, let img = UIImage(data: data) { onPick(img) }
                    item = nil
                }
            }
        }
    }
}

#endif
