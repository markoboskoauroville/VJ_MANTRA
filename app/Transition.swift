// Transition.swift: THE TRANSITION between visualizations, the app side (v14, 20.12.2026). Marko: "when I switch the visualization
// to a different preset there should not be a hard cut. There should be one transition I define in settings, or it's on the screen
// so I can use the mouse to change transitions ... Seconds or frames? Both."
// The page does the mixing (web/transition.js, OBS's kinds rewritten); this keeps the choice (UserDefaults), sends it to the page,
// and draws the control that is always on screen under the visualization's name: the kind with its options (direction, swipe in /
// out, luma pattern, softness, invert, colour) and the length with a seconds / frames switch (frames at the recorder's frame rate;
// changing one shows the other). Every way of switching goes through the page's load(), so all of them transition: knob 16, the
// dropdown, the search, favourites, back / forward, the Launchkey's pads and keys, the mouse. Default: Fade 1.0 s.
// The app has no separate Settings window: this control IS the setting, remembered between starts (and in the API).
import SwiftUI

final class Transition: ObservableObject {
    static let shared = Transition()
    static let kinds: [(String, String)] = [("cut", "Cut"), ("blend", "Blend (engine)"), ("fade", "Fade"), ("swipe", "Swipe"),
                                            ("slide", "Slide"), ("fadecolour", "Fade to colour"), ("luma", "Luma wipe")]
    static let lumas: [(String, String)] = [("linear-h", "Linear, left to right"), ("linear-v", "Linear, top to bottom"),
        ("linear-topleft", "Diagonal from top left"), ("linear-topright", "Diagonal from top right"), ("barndoor-h", "Barn door, sideways"),
        ("barndoor-v", "Barn door, up and down"), ("iris", "Iris (circle)"), ("clock", "Clock"), ("box", "Box"), ("blinds-h", "Blinds"),
        ("checkerboard", "Checkerboard"), ("spiral", "Spiral"), ("fan", "Fan"), ("diamond", "Diamond")]
    static let dirs = ["left", "right", "up", "down"]

    private let ud = UserDefaults.standard
    @Published var kind: String { didSet { changed() } }
    @Published var len: Double { didSet { changed() } }
    @Published var unit: String { didSet { changed() } }          // "s" | "f"
    @Published var dir: String { didSet { changed() } }
    @Published var swipeIn: Bool { didSet { changed() } }
    @Published var luma: String { didSet { changed() } }
    @Published var softness: Double { didSet { changed() } }
    @Published var invert: Bool { didSet { changed() } }
    @Published var white: Bool { didSet { changed() } }            // fade to colour: white instead of black

    private init() {
        let ud = UserDefaults.standard                           // a local: a closure may not capture self before init ends
        kind = Transition.kinds.contains { $0.0 == ud.string(forKey: "tr.kind") } ? ud.string(forKey: "tr.kind")! : "fade"
        len = ud.object(forKey: "tr.len") as? Double ?? 1.0
        unit = ud.string(forKey: "tr.unit") == "f" ? "f" : "s"
        dir = Transition.dirs.contains(ud.string(forKey: "tr.dir") ?? "") ? ud.string(forKey: "tr.dir")! : "left"
        swipeIn = ud.object(forKey: "tr.swipeIn") as? Bool ?? true
        luma = Transition.lumas.contains { $0.0 == ud.string(forKey: "tr.luma") } ? ud.string(forKey: "tr.luma")! : "linear-h"
        softness = ud.object(forKey: "tr.soft") as? Double ?? 0.1
        invert = ud.bool(forKey: "tr.invert")
        white = ud.bool(forKey: "tr.white")
    }
    /// the frame rate transitions count in: the source's while ganged (v15), else the recorder's
    var fps: Double { Gang.shared.screen && Gang.shared.ganged && Gang.shared.url != nil ? Gang.shared.fps : Double(VideoRec.shared.fps) }
    var frames: Int { max(1, Int((unit == "f" ? len : len * Double(fps)).rounded())) }
    var seconds: Double { unit == "f" ? len / Double(fps) : len }
    var name: String { Transition.kinds.first { $0.0 == kind }?.1 ?? kind }
    var lengthText: String {
        if kind == "cut" { return "" }
        return unit == "f" ? "\(Int(len)) f = \(String(format: "%.2f", seconds)) s" : String(format: "%.2g s = %d f", len, frames)
    }
    var opts: [String: Any] {
        ["kind": kind, "len": len, "unit": unit, "fps": fps, "dir": dir, "swipeIn": swipeIn, "luma": luma, "softness": softness,
         "invert": invert, "colour": white ? [1, 1, 1] : [0, 0, 0]]
    }
    private func changed() {
        ud.set(kind, forKey: "tr.kind"); ud.set(len, forKey: "tr.len"); ud.set(unit, forKey: "tr.unit"); ud.set(dir, forKey: "tr.dir")
        ud.set(swipeIn, forKey: "tr.swipeIn"); ud.set(luma, forKey: "tr.luma"); ud.set(softness, forKey: "tr.soft")
        ud.set(invert, forKey: "tr.invert"); ud.set(white, forKey: "tr.white")
        push()
        Recorder.shared.log("transition", opts)                         // v15: in the ganged take's event list (and the take)
    }
    /// to the page (after its start, on every change, and when the recorder's frame rate changes)
    func push() {
        guard Stage.shared.ready, let d = try? JSONSerialization.data(withJSONObject: opts), let s = String(data: d, encoding: .utf8) else { return }
        Stage.shared.run("window.VJTrans && VJTrans.set(\(s))")
    }
    /// switch seconds <-> frames keeping the same length
    func setUnit(_ u: String) {
        guard u != unit else { return }
        let f = Double(fps)
        if u == "f" { len = (len * f).rounded(); unit = "f" } else { len = (len / f * 100).rounded() / 100; unit = "s" }
    }
    /// the Launchkey (Shift + top pad 1 / 2): the next kind; the next length of 0.5, 1, 2, 4 s (or 6, 12, 25, 50 f)
    func nextKind() { let i = Transition.kinds.firstIndex { $0.0 == kind } ?? 0; kind = Transition.kinds[(i + 1) % Transition.kinds.count].0 }
    func nextLength() {
        let steps: [Double] = unit == "f" ? [6, 12, 25, 50] : [0.5, 1, 2, 4]
        len = steps.first { $0 > len + 1e-6 } ?? steps[0]
    }
    func route(_ b: [String: Any]) -> [String: Any] {
        if let k = b["kind"] as? String, Transition.kinds.contains(where: { $0.0 == k }) { kind = k }
        if let u = b["unit"] as? String, u == "s" || u == "f" { if b["len"] == nil { setUnit(u) } else { unit = u } }
        if let l = (b["len"] as? NSNumber)?.doubleValue, l >= 0 { len = l }
        if let d = b["dir"] as? String, Transition.dirs.contains(d) { dir = d }
        if let x = b["swipeIn"] as? Bool { swipeIn = x }
        if let l = b["luma"] as? String, Transition.lumas.contains(where: { $0.0 == l }) { luma = l }
        if let s = (b["softness"] as? NSNumber)?.doubleValue { softness = max(0, min(1, s)) }
        if let x = b["invert"] as? Bool { invert = x }
        if let x = b["white"] as? Bool { white = x }
        var j = opts; j["ok"] = true; j["frames"] = frames; j["seconds"] = seconds; j["name"] = name
        j["kinds"] = Transition.kinds.map { $0.0 }; j["lumas"] = Transition.lumas.map { $0.0 }
        return j
    }
}

/// always on screen under the visualization's name: TRANSITION kind + options, LENGTH with s / f
struct TransitionBar: View {
    @ObservedObject var tr = Transition.shared
    @ObservedObject var rec = VideoRec.shared
    @State private var text = ""
    @FocusState private var editing: Bool
    private let green = Color(red: 0x33 / 255.0, green: 0xD1 / 255.0, blue: 0x7A / 255.0)
    var body: some View {
        HStack(spacing: 8) {
            Text("TRANSITION").font(.system(size: 10, weight: .heavy)).tracking(0.6).foregroundStyle(.white.opacity(0.6))
            Menu {
                Section("Kind") { ForEach(Transition.kinds, id: \.0) { k in Button((tr.kind == k.0 ? "✓ " : "") + k.1) { tr.kind = k.0 } } }
                if tr.kind == "swipe" || tr.kind == "slide" {
                    Section("Direction") { ForEach(Transition.dirs, id: \.self) { d in Button((tr.dir == d ? "✓ " : "") + d.capitalized) { tr.dir = d } } }
                }
                if tr.kind == "swipe" {
                    Button((tr.swipeIn ? "✓ " : "") + "Swipe in (the new one over the old)") { tr.swipeIn = true }
                    Button((!tr.swipeIn ? "✓ " : "") + "Swipe out (the old one away over the new)") { tr.swipeIn = false }
                }
                if tr.kind == "luma" {
                    Section("Pattern") { ForEach(Transition.lumas, id: \.0) { l in Button((tr.luma == l.0 ? "✓ " : "") + l.1) { tr.luma = l.0 } } }
                    Section("Softness") { ForEach([0.0, 0.05, 0.1, 0.25, 0.5], id: \.self) { s in Button((abs(tr.softness - s) < 0.001 ? "✓ " : "") + String(format: "%.2f", s)) { tr.softness = s } } }
                    Button((tr.invert ? "✓ " : "") + "Invert") { tr.invert.toggle() }
                }
                if tr.kind == "fadecolour" {
                    Button((!tr.white ? "✓ " : "") + "Through black") { tr.white = false }
                    Button((tr.white ? "✓ " : "") + "Through white") { tr.white = true }
                }
            } label: { Text(label).font(.system(size: 12, weight: .semibold)) }
                .menuStyle(.borderlessButton).fixedSize()
            if tr.kind != "cut" {
                TextField("", text: $text)
                    .textFieldStyle(.plain).font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .frame(width: 42).padding(.horizontal, 4).padding(.vertical, 2)
                    .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
                    .focused($editing)
                    .onSubmit { if let v = Double(text.replacingOccurrences(of: ",", with: ".")), v >= 0 { tr.len = tr.unit == "f" ? v.rounded() : v }; text = shown }
                HStack(spacing: 0) {
                    unitButton("s"); unitButton("f")
                }
                Text(tr.unit == "f" ? String(format: "= %.2f s", tr.seconds) : "= \(tr.frames) f at \(Gang.shared.armed ? Gang.shared.fpsText : String(rec.fps))")
                    .font(.system(size: 10).monospacedDigit()).foregroundStyle(.white.opacity(0.6))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .solidPanel(8)
        .onAppear { text = shown }
        .onChange(of: tr.len) { _, _ in if !editing { text = shown } }
        .onChange(of: tr.unit) { _, _ in text = shown }
        .onChange(of: rec.fps) { _, _ in tr.push() }
        .help("How one visualization turns into the next, for every way of switching. Length in seconds or frames (frames at the recorder's frame rate).")
    }
    private var shown: String { tr.unit == "f" ? String(Int(tr.len)) : String(format: "%g", tr.len) }
    private var label: String {
        switch tr.kind {
        case "swipe", "slide": return "\(tr.name) \(tr.dir)"
        case "luma": return "Luma: " + (Transition.lumas.first { $0.0 == tr.luma }?.1 ?? tr.luma)
        default: return tr.name
        }
    }
    private func unitButton(_ u: String) -> some View {
        Button { tr.setUnit(u) } label: {
            Text(u == "s" ? "sec" : "frames").font(.system(size: 10, weight: .bold)).padding(.horizontal, 6).frame(height: 18)
                .background(tr.unit == u ? green : Color.white, in: RoundedRectangle(cornerRadius: 3)).foregroundStyle(.black)
        }.buttonStyle(.plain)
    }
}
