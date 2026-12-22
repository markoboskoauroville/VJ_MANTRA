// HelpLine.swift: THE HELP LINE AT THE TOP (v9, 20.12.2026). Marko: "when I turn the knob on E16, the help line is at the top. I can
// read what I'm doing. And also for Novation, same thing, interaction, while operating the hardware." Up to v8 the help showed only
// when the mouse rested on an on-screen knob (KnobHelp); a turn on the real E16 showed nothing but the OLED. Now every touch of a
// control from the hardware (E16, Launchkey), from the on-screen Launchkey and from the API writes one line at the top centre:
//   "E16 knob 1 · Zoom: flies into the picture ...: 1.25"
// It stays 4 seconds after the last touch. The mouse on the on-screen E16 keeps its hover help (no double line). It is SwiftUI over
// the stage, never in a recording (VideoRec records the page only).
import SwiftUI

final class HelpLine: ObservableObject {
    static let shared = HelpLine()
    struct Line: Equatable { var device: String; var name: String; var what: String; var value: String }
    @Published private(set) var line: Line?
    @Published private(set) var at = Date.distantPast

    func show(device: String, name: String, what: String, value: String) {
        line = Line(device: device, name: name, what: what, value: value)
        vlog("touch", "\(device) · \(name): \(value)")
        at = Date()
    }
    /// the device word for a VJ source ("" = do not show: the mouse on the on-screen E16 has its own hover help)
    static func device(_ source: String) -> String {
        switch source {
        case "screen", "": return ""
        case "e16", "api-e16": return "E16"
        case let s where s.hasPrefix("novation"): return "Launchkey"
        case "api": return "API"
        default: return source
        }
    }
    /// a knob of the fixed set (index 0..14) or knob 16 (index 15) was touched from `source`
    func knob(_ index: Int, _ p: Param?, source: String, control: String? = nil) {
        let dev = HelpLine.device(source)
        guard !dev.isEmpty else { return }
        let vj = VJ.shared
        let where_ = control ?? "knob \(index + 1)"
        if let p {
            let w = p.help.isEmpty ? KnobHelp.words[p.key] : (p.word, p.help)
            let state = p.isSwitch ? VJ.fmt(vj.value(p), p) : "\(VJ.fmt(vj.value(p), p))\(vj.isOn(p) ? "" : " (off: the visualization's own)")"
            show(device: "\(dev) \(where_)", name: w?.0 ?? p.label, what: w?.1 ?? p.what, value: state)
        } else if index == 15 {
            show(device: "\(dev) \(where_)", name: "Visualization", what: UIState.shared.search ? "moves the selection in the search; push loads it" : "steps to the next or previous visualization",
                 value: vj.flash?.0 ?? vj.preset)
        }
    }
}

struct HelpLineView: View {
    @ObservedObject var help = HelpLine.shared
    @State private var now = Date()
    private let t = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
    var body: some View {
        Group {
            if let l = help.line, now.timeIntervalSince(help.at) < 4 || help.at > now {
                HStack(spacing: 8) {
                    Text(l.device.uppercased()).font(.system(size: 11, weight: .heavy)).tracking(0.6)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color(red: 0x33 / 255.0, green: 0xD1 / 255.0, blue: 0x7A / 255.0), in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(Color.black)
                    Text(l.name + ":").font(.system(size: 14, weight: .bold)).foregroundStyle(.white).lineLimit(1).fixedSize()
                    Text(l.what).font(.system(size: 13)).foregroundStyle(.white.opacity(0.85)).lineLimit(3)      // v28: wraps in a narrow dock
                    if !l.value.isEmpty {
                        Text(": " + l.value).font(.system(size: 14, weight: .bold).monospacedDigit()).foregroundStyle(.white).lineLimit(1).fixedSize()
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 7)
                .frame(maxWidth: 900)
                .solidPanel(8)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: help.line)
        .onReceive(t) { now = $0 }
        .onChange(of: help.at) { _, v in now = max(now, v) }
    }
}
