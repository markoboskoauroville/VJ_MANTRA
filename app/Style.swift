// Style.swift (v22, item 179 step 5): ONE system for every dock (the strategy tab's corrections, 21.12.2026).
// Sans only; dock titles 11 caps +6 %; labels and values 12 (values copper, tabular); nothing under 11. Unit 8: padding 12,
// gap 8, between groups 16; radius docks 8, controls 6; control height 28 (22 in dense lists).
// THREE buttons: SWITCH (on green #33D17A fill, dark text; off white outline), ACTION (#2A2725, white text), DANGER (red: PANIC).
// Colour meaning: green = on, white = off, copper = value / his hand, red = PANIC and recording only. No blue.
import SwiftUI

enum Style {
    static let unit: CGFloat = 8
    static let pad: CGFloat = 12
    static let gap: CGFloat = 8
    static let group: CGFloat = 16
    static let dockRadius: CGFloat = 8
    static let radius: CGFloat = 6
    static let control: CGFloat = 28
    static let dense: CGFloat = 22
    static let green = Color(red: 0x33 / 255.0, green: 0xD1 / 255.0, blue: 0x7A / 255.0)
    static let copper = Color(red: 0.85, green: 0.52, blue: 0.25)
    static let action = Color(red: 0x2A / 255.0, green: 0x27 / 255.0, blue: 0x25 / 255.0)
    static let danger = Color(red: 0.88, green: 0.20, blue: 0.18)
    static let title = Font.system(size: 11, weight: .bold)
    static let label = Font.system(size: 12)
    static let value = Font.system(size: 12).monospacedDigit()
}

/// ACTION: does something once (Back, Forward, Prev vis, WINDOW, Load picture, OPEN SOURCE)
struct ActionFace: View {
    let text: String
    var width: CGFloat? = nil
    var height: CGFloat = Style.control
    var body: some View {
        Text(text).font(.system(size: 12, weight: .bold)).lineLimit(1)
            .padding(.horizontal, width == nil ? 10 : 0).frame(width: width, height: height)
            .background(Style.action, in: RoundedRectangle(cornerRadius: Style.radius))
            .foregroundStyle(Color.white).contentShape(Rectangle())
    }
}

/// DANGER: PANIC only (and REC while recording)
struct DangerFace: View {
    let text: String
    var width: CGFloat? = nil
    var body: some View {
        Text(text).font(.system(size: 12, weight: .heavy)).lineLimit(1)
            .padding(.horizontal, width == nil ? 10 : 0).frame(width: width, height: Style.control)
            .background(Style.danger, in: RoundedRectangle(cornerRadius: Style.radius))
            .foregroundStyle(Color.white).contentShape(Rectangle())
    }
}

/// rows that wrap: a bar reflows into more rows when its dock is narrow, then the dock scrolls (never cut)
struct FlowRow: Layout {
    var spacing: CGFloat = Style.gap
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > maxW { y += rowH + spacing; x = 0; rowH = 0 }
            x += s.width + spacing; rowH = max(rowH, max(s.height, Style.control)); widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowH)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = b.minX, y = b.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > b.minX && x + s.width > b.maxX { y += rowH + spacing; x = b.minX; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y + (Style.control - s.height) / 2), proposal: ProposedViewSize(s))
            x += s.width + spacing; rowH = max(rowH, max(s.height, Style.control))
        }
    }
}
