#if os(iOS)
import SwiftUI
import UIKit

// Form fields filled on the page, as in a desktop viewer: every widget gets a light-blue box over
// the rendered page; text fields turn into a text field on tap, check boxes and radio buttons
// toggle, combo boxes open a menu, list boxes are lists, and an unsigned signature field opens
// the "Add signature" sheet. Every change goes through the engine (nexpdf_fill_form_field and
// friends), then the page is rendered again, so what the overlay shows is always the PDF.

/// Hosts the SwiftUI overlay of one page. It only takes touches inside a widget, so the page's
/// own gestures (tools, double tap, selection) keep working everywhere else.
final class FormOverlayContainer: UIView {
    /// Widget boxes in this view's coordinates.
    var activeRects: [CGRect] = []

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        activeRects.contains { $0.insetBy(dx: -2, dy: -2).contains(point) }
    }
}

let FORM_FILL = Color(red: 0.80, green: 0.88, blue: 1.0).opacity(0.45)
let FORM_FOCUS = Color(red: 0.16, green: 0.42, blue: 0.92)

/// The overlay of one page: one view per widget, placed through the page's display geometry
/// (crop box, /Rotate, /UserUnit), so it lines up at every zoom and on rotated pages.
struct PageFormOverlay: View {
    @ObservedObject var model: DocModel
    let page: Int
    /// Scrolls a box (overlay coordinates) into view above the keyboard.
    var reveal: (CGRect) -> Void

    var body: some View {
        GeometryReader { g in
            let geo = model.geometry(page)
            let k = g.size.width / max(1, geo.size.width)
            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach(model.formWidgets(on: page)) { item in
                    let r = geo.rectToView(item.widget.rect, k)
                    FormWidgetView(model: model, field: item.field, widget: item.widget,
                                   ptScale: k * CGFloat(geo.userUnit), size: r.size, reveal: { reveal(r) })
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)
                }
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
        }
        // The page is always white paper: keep the editors light in dark mode too.
        .environment(\.colorScheme, .light)
        .ignoresSafeArea()
    }
}

/// One widget, by field kind.
struct FormWidgetView: View {
    @ObservedObject var model: DocModel
    let field: FormField
    let widget: FormWidget
    /// View units per PDF point.
    let ptScale: CGFloat
    let size: CGSize
    var reveal: () -> Void

    var body: some View {
        switch field.kind {
        case "text":
            FormTextWidget(model: model, field: field, ptScale: ptScale, size: size, reveal: reveal)
        case "checkbox", "radio":
            FormToggleWidget(model: model, field: field, widget: widget)
        case "choice":
            if field.combo {
                FormComboWidget(model: model, field: field, ptScale: ptScale, size: size, reveal: reveal)
            } else {
                FormListWidget(model: model, field: field, ptScale: ptScale, size: size)
            }
        case "signature":
            FormSignatureWidget(model: model, field: field, size: size)
        default:
            EmptyView()
        }
    }
}

/// The light-blue box every idle widget shows (a red edge for an empty required field).
struct FormFieldBox: View {
    var focused = false
    var missing = false
    var body: some View {
        Rectangle().fill(FORM_FILL)
            .overlay(Rectangle().stroke(focused ? FORM_FOCUS : missing ? Color.red.opacity(0.55) : FORM_FOCUS.opacity(0.25),
                                        lineWidth: focused ? 1.5 : 0.75))
            .contentShape(Rectangle())
    }
}

/// Font size of a field in view units: its /DA size, or auto (fits the box, like a viewer does).
func formFontSize(_ f: FormField, ptScale: CGFloat, height: CGFloat) -> CGFloat {
    if let s = f.fontSize { return CGFloat(s) * ptScale }
    if f.multiline || f.kind == "choice" && !f.combo { return 12 * ptScale }
    let hPt = height / max(0.01, ptScale)
    return max(6, min(14, (hPt - 4) * 0.72)) * ptScale
}

func formTextAlignment(_ f: FormField) -> TextAlignment {
    f.align == "center" ? .center : f.align == "right" ? .trailing : .leading
}

func formFrameAlignment(_ f: FormField) -> Alignment {
    f.align == "center" ? .center : f.align == "right" ? .trailing : .leading
}

// MARK: - text

struct FormTextWidget: View {
    @ObservedObject var model: DocModel
    let field: FormField
    let ptScale: CGFloat
    let size: CGSize
    var reveal: () -> Void
    @State private var editing = false
    @State private var text = ""
    @FocusState private var focused: Bool

    private var fontSize: CGFloat { formFontSize(field, ptScale: ptScale, height: size.height) }
    private var colour: Color { Color(hex: field.textColor ?? "#000000") }
    private var pad: CGFloat { 2 * ptScale }

    var body: some View {
        ZStack {
            if editing {
                editor
                    .font(.system(size: fontSize, design: field.comb ? .monospaced : .default))
                    .foregroundColor(colour)
                    .focused($focused)
                    .background(Color.white)
                    .overlay(Rectangle().stroke(FORM_FOCUS, lineWidth: 1.5))
                    .onChange(of: text) { v in
                        if let m = field.maxLen, m > 0, v.count > m { text = String(v.prefix(m)) }
                    }
                    .onChange(of: focused) { f in if !f { commit() } }
                    .onDisappear { if editing { commit() } }
            } else {
                FormFieldBox(missing: field.required && field.value.isEmpty)
                    .onTapGesture(perform: begin)
            }
        }
        .accessibilityElement(children: editing ? .contain : .ignore)
        .accessibilityLabel(field.name)
        .accessibilityValue(field.password ? "" : field.value)
        .accessibilityAddTraits(editing ? [] : .isButton)
        .accessibilityIdentifier("formField." + field.name)
    }

    @ViewBuilder private var editor: some View {
        if field.multiline {
            TextEditor(text: $text)
                .multilineTextAlignment(formTextAlignment(field))
                .padding(.horizontal, max(0, pad - 4))
        } else if field.password {
            SecureField("", text: $text)
                .multilineTextAlignment(formTextAlignment(field))
                .submitLabel(.done)
                .onSubmit { focused = false }
                .padding(.horizontal, pad)
        } else {
            TextField("", text: $text)
                .multilineTextAlignment(formTextAlignment(field))
                .modifier(Kerning(value: combKerning))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit { focused = false }
                .padding(.horizontal, pad)
        }
    }

    /// Comb fields spread their characters over max_len equal cells.
    private var combKerning: CGFloat {
        guard field.comb, let m = field.maxLen, m > 0 else { return 0 }
        return max(0, size.width / CGFloat(m) - fontSize * 0.6)
    }

    private func begin() {
        text = field.value
        editing = true
        reveal()
        // Once the editor is in the hierarchy.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { focused = true }
    }

    private func commit() {
        guard editing else { return }
        editing = false
        if text != field.value { model.fillField(field, value: text) }
    }
}

/// Letter spacing for comb fields (iOS 16+; plain spacing before).
struct Kerning: ViewModifier {
    let value: CGFloat
    func body(content: Content) -> some View {
        if #available(iOS 16, *), value > 0 { content.kerning(value) } else { content }
    }
}

// MARK: - check boxes and radio buttons

struct FormToggleWidget: View {
    @ObservedObject var model: DocModel
    let field: FormField
    let widget: FormWidget

    var body: some View {
        let on = field.isOn(widget)
        FormFieldBox()
            .onTapGesture {
                if field.kind == "radio" {
                    if let s = widget.onState, !on { model.fillField(field, value: s) }
                } else {
                    model.fillField(field, value: on ? "false" : "true")
                }
            }
            .accessibilityElement()
            .accessibilityLabel(field.name)
            .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("formField." + field.name + (field.kind == "radio" ? "." + (widget.onState ?? "") : ""))
    }
}

// MARK: - combo boxes

struct FormComboWidget: View {
    @ObservedObject var model: DocModel
    let field: FormField
    let ptScale: CGFloat
    let size: CGSize
    var reveal: () -> Void

    var body: some View {
        if field.editable {
            // Typed or picked: a text field with the option menu at its trailing edge.
            FormTextWidget(model: model, field: field, ptScale: ptScale, size: size, reveal: reveal)
                .overlay(menu(label: chevron.frame(width: min(size.width / 3, max(18, size.height)), height: size.height)), alignment: .trailing)
        } else {
            menu(label: ZStack(alignment: .trailing) { FormFieldBox(); chevron })
        }
    }

    private var chevron: some View {
        Image(systemName: "chevron.down")
            .font(.system(size: max(7, min(size.height * 0.45, 16)), weight: .semibold))
            .foregroundColor(FORM_FOCUS)
            .padding(.trailing, 3)
    }

    private func menu<L: View>(label: L) -> some View {
        Menu {
            ForEach(field.options, id: \.self) { o in
                Button {
                    if !field.selected.contains(o.value) { model.fillField(field, value: o.value) }
                } label: {
                    if field.selected.contains(o.value) { Label(o.text, systemImage: "checkmark") } else { Text(o.text) }
                }
            }
        } label: {
            label.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityLabel(field.name)
        .accessibilityValue(field.options.first { $0.value == field.value }?.text ?? field.value)
        .accessibilityIdentifier("formField." + field.name)
    }
}

// MARK: - list boxes

struct FormListWidget: View {
    @ObservedObject var model: DocModel
    let field: FormField
    let ptScale: CGFloat
    let size: CGSize

    var body: some View {
        let fs = formFontSize(field, ptScale: ptScale, height: size.height)
        ScrollView(.vertical, showsIndicators: true) {
            VStack(spacing: 0) {
                ForEach(field.options, id: \.self) { o in
                    let on = field.selected.contains(o.value)
                    Text(o.text)
                        .font(.system(size: fs))
                        .lineLimit(1)
                        .foregroundColor(on ? .white : Color(hex: field.textColor ?? "#000000"))
                        .frame(maxWidth: .infinity, alignment: formFrameAlignment(field))
                        .padding(.horizontal, 2 * ptScale)
                        .frame(height: fs * 1.2)
                        .background(on ? FORM_FOCUS : Color.clear)
                        .contentShape(Rectangle())
                        .onTapGesture { pick(o.value) }
                        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
                }
            }
        }
        .background(Color.white)
        .overlay(Rectangle().stroke(FORM_FOCUS.opacity(0.5), lineWidth: 1))
        .accessibilityIdentifier("formField." + field.name)
    }

    private func pick(_ v: String) {
        if field.multiSelect {
            var sel = field.selected
            if let i = sel.firstIndex(of: v) { sel.remove(at: i) } else { sel.append(v) }
            // Keep the options' order.
            let ordered = field.options.map(\.value).filter { sel.contains($0) }
            model.fillField(field, values: ordered)
        } else if !field.selected.contains(v) {
            model.fillField(field, value: v)
        }
    }
}

// MARK: - signature fields

struct FormSignatureWidget: View {
    @ObservedObject var model: DocModel
    let field: FormField
    let size: CGSize

    var body: some View {
        ZStack {
            FormFieldBox(missing: field.required && !field.hasAppearance)
            if !field.hasAppearance && size.height >= 14 {
                HStack(spacing: 4) {
                    Image(systemName: "signature")
                    if size.width > 90 { Text(t("sig_here")).lineLimit(1) }
                }
                .font(.system(size: max(8, min(size.height * 0.4, 15)), weight: .medium))
                .foregroundColor(FORM_FOCUS)
            }
        }
        .onTapGesture { model.signatureRequest = field.name }
        .accessibilityElement()
        .accessibilityLabel(t("sig_add"))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("formField." + field.name)
    }
}

#endif
