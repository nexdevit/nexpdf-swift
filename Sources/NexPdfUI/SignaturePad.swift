#if os(iOS)
import SwiftUI
import UIKit

/// Stored hand signatures (same JSON shape as Android: {c, a, w, s}).
enum SignatureStore {
    static let key = "signatures"

    static func load() -> [SavedSignature] {
        guard let d = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([SavedSignature].self, from: d)) ?? []
    }

    static func save(_ list: [SavedSignature]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: key)
    }
}

extension SavedSignature {
    /// Ink strokes ("x,y;x,y|x,y;…") and a width in PDF space for a box on the displayed page (display points, top-left
    /// origin), mapped through the page's display matrix so the signature stays upright on
    /// rotated pages.
    func pdfStrokes(view r: CGRect, geometry g: PageGeometry) -> (String, Double) {
        let strokes = s.filter { $0.count >= 4 }.map { st in
            stride(from: 0, to: st.count - 1, by: 2).map { k in
                let p = g.toPdf(CGPoint(x: r.minX + st[k] * r.width, y: r.minY + st[k + 1] * r.height))
                return String(format: "%.2f,%.2f", locale: Locale(identifier: "en_US_POSIX"), p.x, p.y)
            }.joined(separator: ";")
        }
        return (strokes.joined(separator: "|"), max(0.6, min(6, self.w * r.width / g.userUnit)))
    }

    /// Normalised strokes for a signature appearance ("x,y;…|…", 0…1).
    var normalisedInk: String {
        s.filter { $0.count >= 4 }.map { st in
            stride(from: 0, to: st.count - 1, by: 2).map { k in
                String(format: "%.4f,%.4f", locale: Locale(identifier: "en_US_POSIX"), st[k], st[k + 1])
            }.joined(separator: ";")
        }.joined(separator: "|")
    }

    func path(in size: CGSize) -> Path {
        var p = Path()
        for st in s where st.count >= 2 {
            p.move(to: CGPoint(x: st[0] * size.width, y: st[1] * size.height))
            for k in stride(from: 2, to: st.count - 1, by: 2) {
                p.addLine(to: CGPoint(x: st[k] * size.width, y: st[k + 1] * size.height))
            }
        }
        return p
    }
}

/// A signature preview at the signature's own aspect ratio.
struct SignatureThumb: View {
    let sig: SavedSignature
    var body: some View {
        GeometryReader { g in
            let a = max(0.3, sig.a)
            let w = min(g.size.width, g.size.height * a), h = w / a
            sig.path(in: CGSize(width: w, height: h))
                .stroke(Color(hex: sig.c), style: StrokeStyle(lineWidth: max(1, sig.w * w), lineCap: .round, lineJoin: .round))
                .frame(width: w, height: h)
                .position(x: g.size.width / 2, y: g.size.height / 2)
        }
    }
}

/// Draw with a finger or Apple Pencil. Strokes are normalised to the drawn area's bounding box.
struct SignaturePadSheet: View {
    var onSave: (SavedSignature) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var strokes: [[CGPoint]] = []
    @State private var current: [CGPoint] = []
    @State private var color = "#1D1B18"
    @State private var width: Double = 3
    private let colours = ["#1D1B18", "#2557D6", "#C62828"]

    var body: some View {
        NavigationView {
            VStack(spacing: 14) {
                Text(t("sig_draw")).font(.subheadline).foregroundColor(.secondary)
                GeometryReader { g in
                    ZStack(alignment: .bottomLeading) {
                        RoundedRectangle(cornerRadius: 10).fill(Color.white)
                        RoundedRectangle(cornerRadius: 10).stroke(Color.gray.opacity(0.35))
                        Rectangle().fill(Color.gray.opacity(0.4)).frame(height: 1).padding(.horizontal, 24).padding(.bottom, 44)
                        Text(t("sig_here")).font(.caption).foregroundColor(.gray).padding(.leading, 26).padding(.bottom, 24)
                        Path { p in
                            for st in strokes + [current] where !st.isEmpty {
                                p.move(to: st[0])
                                st.dropFirst().forEach { p.addLine(to: $0) }
                            }
                        }
                        .stroke(Color(hex: color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
                    }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { v in
                            let p = CGPoint(x: min(max(0, v.location.x), g.size.width), y: min(max(0, v.location.y), g.size.height))
                            current.append(p)
                        }
                        .onEnded { _ in
                            if current.count == 1, let p = current.first { current.append(CGPoint(x: p.x + 0.5, y: p.y + 0.5)) }
                            strokes.append(current)
                            current = []
                        })
                }
                .frame(height: 240)
                .accessibilityIdentifier("signaturePad")
                HStack(spacing: 16) {
                    ForEach(colours, id: \.self) { c in
                        Circle().fill(Color(hex: c)).frame(width: 28, height: 28)
                            .overlay(Circle().stroke(Color.accentColor, lineWidth: c == color ? 3 : 0).padding(-4))
                            .onTapGesture { color = c }
                    }
                    Spacer()
                    Slider(value: $width, in: 1.5...7).frame(width: 140)
                }
                HStack {
                    Button(t("sig_clear")) { strokes = []; current = [] }
                    Spacer()
                    Button(t("sig_save")) { save() }.buttonStyle(.borderedProminent).disabled(strokes.isEmpty)
                }
                Spacer()
            }
            .padding()
            .navigationTitle(t("sig_new"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(t("cancel")) { dismiss() } } }
        }
    }

    private func save() {
        let all = strokes.flatMap { $0 }
        guard let minX = all.map(\.x).min(), let maxX = all.map(\.x).max(), let minY = all.map(\.y).min(), let maxY = all.map(\.y).max() else { return }
        let pad = width
        let x0 = minX - pad, y0 = minY - pad
        let bw = max(10, maxX - minX + 2 * pad), bh = max(10, maxY - minY + 2 * pad)
        let s = strokes.map { st in st.flatMap { [Double(($0.x - x0) / bw), Double(($0.y - y0) / bh)] } }
        onSave(SavedSignature(c: color, a: Double(bw / bh), w: width / Double(bw), s: s))
        dismiss()
    }
}

/// The saved signatures: tap to use, swipe to delete, or draw a new one.
struct SignatureListSheet: View {
    var onPick: (SavedSignature) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var list = SignatureStore.load()
    @State private var drawing = false
    @Environment(\.nexUI) private var ui

    var body: some View {
        NavigationView {
            List {
                Section(footer: Text(t("sig_saved_list"))) {
                    ForEach(list) { sig in
                        Button { onPick(sig); dismiss() } label: {
                            SignatureThumb(sig: sig).frame(height: 70).padding(.vertical, 4)
                        }
                    }
                    .onDelete { idx in
                        list.remove(atOffsets: idx)
                        SignatureStore.save(list)
                    }
                    Button { drawing = true } label: { Label(t("sig_new"), systemImage: "plus") }
                }
            }
            .navigationTitle(t("sig_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(t("close")) { dismiss() } } }
            .sheet(isPresented: $drawing) {
                SignaturePadSheet { sig in
                    list.insert(sig, at: 0)
                    SignatureStore.save(list)
                    onPick(sig)
                    dismiss()
                }
                .environment(\.nexUI, ui)
                .accentColor(ui.accent)
            }
        }
    }
}

#endif
