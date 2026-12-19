// make_icon.swift: the icon, drawn at every build (on GitHub): a MilkDrop-like glow of rings in the E16's colours on black,
// VJ in the middle, the version under it (version-visible.md). swift make_icon.swift <version>
import AppKit
let v = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "?"
let S = 1024
let img = NSImage(size: NSSize(width: S, height: S))
img.lockFocus()
NSColor(calibratedRed: 0.03, green: 0.03, blue: 0.05, alpha: 1).setFill()
NSBezierPath(roundedRect: NSRect(x: 40, y: 40, width: 944, height: 944), xRadius: 200, yRadius: 200).fill()
let cols: [NSColor] = [NSColor(calibratedRed: 1, green: 0.5, blue: 0, alpha: 1), NSColor(calibratedRed: 0, green: 0.87, blue: 1, alpha: 1),
                       NSColor(calibratedRed: 0.87, green: 0, blue: 1, alpha: 1), NSColor(calibratedRed: 1, green: 0.85, blue: 0.2, alpha: 1)]
for i in 0..<14 {
    let r = CGFloat(110 + i * 26)
    let p = NSBezierPath(ovalIn: NSRect(x: 512 - r, y: 560 - r, width: 2 * r, height: 2 * r))
    p.lineWidth = 10
    cols[i % cols.count].withAlphaComponent(CGFloat(0.85 - Double(i) * 0.05)).setStroke()
    p.stroke()
}
let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 220, weight: .heavy), .foregroundColor: NSColor.white]
let t = "VJ" as NSString
let ts = t.size(withAttributes: a)
t.draw(at: NSPoint(x: 512 - ts.width / 2, y: 560 - ts.height / 2), withAttributes: a)
let b: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 110, weight: .bold), .foregroundColor: NSColor(white: 0.85, alpha: 1)]
let vs = "v\(v)" as NSString
let s2 = vs.size(withAttributes: b)
vs.draw(at: NSPoint(x: 512 - s2.width / 2, y: 90), withAttributes: b)
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "icon_1024.png"))
