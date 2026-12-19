// Honeycomb.swift: the soft honeycomb behind everything (Marko, 14.12.2026: "The skin called Copper has this beehive pattern behind.
// I want this on every skin, and everywhere in my apps ... very soft. Everywhere, beehives."). Rule: modules/honeycomb-background.md.
// Copied UNCHANGED into the app's sources. Drawn in code, no image file, crisp on Retina. Very soft: thin hairline hexagons, a few
// percent lighter than the background (3 to 6 %), cells about 28 to 40 px across, no fill, no glow. Tint it by the BACKGROUND's
// hue (a light tone of it), never by the accent.
//
//   Honeycomb()                                  SwiftUI view, fills its space; put it behind the panels (a ZStack, or .background)
//   Honeycomb(tint: Color(...), strength: 0.05)  tint = a light tone of the background; strength = hairline opacity (0.03 ... 0.06)
//   HoneycombNSView(tint: NSColor, strength:)    AppKit view for windows that are not SwiftUI (AppKit apps); put it first in the content view
//   HoneycombGeometry.path(size:cell:)           the CGPath both use (cell = distance across the flats, points)
import SwiftUI
import AppKit

enum HoneycombGeometry {
    static let defaultCell: CGFloat = 33          // about 28 to 40 px across
    /// all hexagon edges that cover `size`, as one path (pointy-top hexagons, rows offset by half a cell)
    static func path(size: CGSize, cell: CGFloat = defaultCell) -> CGPath {
        let w = max(10, cell), r = w / 1.7320508, rowStep = r * 1.5
        let path = CGMutablePath()
        var row = 0
        var cy: CGFloat = 0
        while cy < size.height + r {
            var cx: CGFloat = (row % 2 == 0) ? 0 : w / 2
            while cx < size.width + w {
                for k in 0..<6 {
                    let a = (Double(k) * 60 + 30) * Double.pi / 180
                    let p = CGPoint(x: cx + r * CGFloat(cos(a)), y: cy + r * CGFloat(sin(a)))
                    if k == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                path.closeSubpath()
                cx += w
            }
            cy += rowStep; row += 1
        }
        return path
    }
}

struct Honeycomb: View {
    var tint: Color = .white
    var strength: Double = 0.05
    var cell: CGFloat = HoneycombGeometry.defaultCell
    var body: some View {
        Canvas { ctx, size in
            ctx.stroke(Path(HoneycombGeometry.path(size: size, cell: cell)), with: .color(tint.opacity(strength)), lineWidth: 0.8)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

final class HoneycombNSView: NSView {
    var tint: NSColor { didSet { needsDisplay = true } }
    var strength: CGFloat { didSet { needsDisplay = true } }
    var cell: CGFloat { didSet { needsDisplay = true } }
    init(tint: NSColor = .white, strength: CGFloat = 0.05, cell: CGFloat = HoneycombGeometry.defaultCell) {
        self.tint = tint; self.strength = strength; self.cell = cell
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.addPath(HoneycombGeometry.path(size: bounds.size, cell: cell))
        ctx.setStrokeColor(tint.withAlphaComponent(strength).cgColor)
        ctx.setLineWidth(0.8)
        ctx.strokePath()
    }
}
