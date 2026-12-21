// LaunchkeyFace.swift: THE ON-SCREEN LAUNCHKEY (v11, 20.12.2026). Marko: "you need to build also Novation emulator at the top so when
// I press any button or knob the same as in the E16 there will be a display at the top giving me hint what this button does, and
// also overlay over the look of this keyboard what each button does."
// The Launchkey Mini MK4 25 drawn as it is laid out: its display, Shift, the pitch and modulation strips on the left, 8 knobs, 16 pads,
// 25 keys. EVERY control carries its label (what it does now: Shift changes the knob labels). A control touched on the hardware (or
// here) lights up for a moment and the help line at the top says what it did. Two ways, like the on-screen E16: click a pad or a
// key, drag a knob up / down, drag a strip; it goes through Launchkey.message, the same path as the hardware. Hover = the help
// line says what the control does. SwiftUI over the stage: never in a recording.
import SwiftUI

private let lkGreen = Color(red: 0x33 / 255.0, green: 0xD1 / 255.0, blue: 0x7A / 255.0)
private let lkCopper = Color(red: 0.85, green: 0.52, blue: 0.25)

struct LaunchkeyFace: View {
    @ObservedObject var lk = Launchkey.shared
    @ObservedObject var vj = VJ.shared
    @ObservedObject var layers = Layers.shared
    @ObservedObject var rec = VideoRec.shared
    @ObservedObject var lib = Library.shared
    @ObservedObject var ear = Ear.shared
    @ObservedObject var ins = Instrument.shared
    @State private var tick = Date()
    private let t = Timer.publish(every: 0.2, on: .main, in: .common).autoconnect()

    func lit(_ id: String) -> Bool { lk.lastControl == id && tick.timeIntervalSince(lk.lastAt) < 0.7 }
    static func hint(_ device: String, _ name: String, _ what: String, _ value: String = "") {
        HelpLine.shared.show(device: "Launchkey " + device, name: name, what: what, value: value)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {                       // its display
                    Text(lk.screen.0).font(.system(size: 11, weight: .semibold))
                    Text(lk.screen.1).font(.system(size: 11, weight: .medium)).opacity(0.8)
                }
                .foregroundStyle(.white).lineLimit(1).frame(width: 150, alignment: .leading)
                .padding(.horizontal, 7).padding(.vertical, 4).background(Color.black, in: RoundedRectangle(cornerRadius: 4))
                Text("LAUNCHKEY MINI MK4 25").font(.system(size: 11, weight: .heavy)).tracking(0.8).foregroundStyle(.white.opacity(0.8))
                Circle().fill(lk.connected ? lkGreen : Color.white).frame(width: 8, height: 8)
                Text(lk.connected ? "connected" : "not plugged in: the screen one works").font(.system(size: 10)).foregroundStyle(.white.opacity(0.6))
                Spacer()
                Button { Act.run("novation.face", ["on": false]) } label: { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(.white.opacity(0.6))
                    .help("Hide the on-screen Launchkey (NOVATION in the top bar brings it back)")
            }
            HStack(alignment: .top, spacing: 12) {
                leftColumn
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) { ForEach(0..<8, id: \.self) { k in knob(k) } }
                    VStack(spacing: 5) {
                        HStack(spacing: 5) { ForEach(0..<8, id: \.self) { i in pad(i) } }
                        HStack(spacing: 5) { ForEach(8..<16, id: \.self) { i in pad(i) } }
                    }
                }
            }
            keys
            HStack(spacing: 6) {                                             // v17: what the two colours on the keys mean
                RoundedRectangle(cornerRadius: 2).fill(lkGreen).frame(width: 12, height: 8)
                Text("what plays" + (ear.now.chord.isEmpty ? "" : ": " + ear.now.chord)).font(.system(size: 9)).foregroundStyle(.white.opacity(0.7))
                RoundedRectangle(cornerRadius: 2).fill(lkCopper).frame(width: 12, height: 8).padding(.leading, 8)
                Text("your keys").font(.system(size: 9)).foregroundStyle(.white.opacity(0.7))
                Spacer()
                OnOffButton(title: ins.keysPlay ? "KEYS PLAY THE INSTRUMENT" : "KEYS LOAD FAVOURITES", on: ins.keysPlay, width: 210) { ins.keysPlay.toggle() }
                    .help("Green: the keys play the instrument (" + (ins.current?.name ?? "none chosen") + "). White: the keys load favourite visualizations. On the Launchkey: Shift + pad 8")
            }
        }
        .padding(10)
        .frame(width: 700)                                   // 52 + 12 + 8 x 66 + 7 x 6 + padding: measured overflow at 640 (v11)
        .fixedSize()
        .solidPanel()
        .onReceive(t) { tick = $0 }
        .onChange(of: lk.lastAt) { _, v in tick = max(tick, v) }
    }

    // MARK: Shift, pitch, modulation
    private var leftColumn: some View {
        VStack(spacing: 6) {
            let sh = lk.shift
            Text("SHIFT").font(.system(size: 9, weight: .heavy)).frame(width: 52, height: 22)
                .background(sh ? lkGreen : Color.white, in: RoundedRectangle(cornerRadius: 4)).foregroundStyle(.black)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(lit("shift") ? lkCopper : .clear, lineWidth: 2))
                .onTapGesture { lk.press("shift", value: sh ? 0 : 127) }
                .onHover { if $0 { LaunchkeyFace.hint("Shift", "Shift", "held: knobs 1-7 become knobs 9-15, knob 8 the visualization (click here: hold / let go)") } }
            HStack(spacing: 6) {
                strip("PITCH", value: Double(lk.bend) / 16383, id: "pitch", springs: true)
                    .onHover { if $0 { LaunchkeyFace.hint("pitch strip", "Spin", "turns the picture while held, back to the visualization's own when let go") } }
                strip("MOD", value: Double(lk.mod) / 127, id: "mod", springs: false)
                    .onHover { if $0 { LaunchkeyFace.hint("modulation strip", "Echo", "how strong the echo copy of the picture is (0 = none)") } }
            }
        }
    }
    private func strip(_ title: String, value: Double, id: String, springs: Bool) -> some View {
        VStack(spacing: 3) {
            GeometryReader { g in
                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.12))
                    RoundedRectangle(cornerRadius: 4).fill(lit(id) ? lkCopper : lkCopper.opacity(0.6)).frame(height: max(3, g.size.height * value))
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { d in
                        let x = max(0, min(1, 1 - d.location.y / g.size.height))
                        if springs { lk.press("pitch", value: Int(x * 16383)) } else { lk.press("mod", value: Int(x * 127)) }
                    }
                    .onEnded { _ in if springs { lk.press("pitch", value: 8192) } })
            }
            .frame(width: 22, height: 96)
            Text(title).font(.system(size: 8, weight: .bold)).foregroundStyle(.white.opacity(0.7))
            Text(springs ? "Spin" : "Echo").font(.system(size: 9)).foregroundStyle(.white)
        }
    }

    // MARK: knobs
    /// what knob k does now (Shift changes it) and its value
    private func knobJob(_ k: Int) -> (String, String, Param?) {
        if lk.shift && k == 7 { return ("Visualization", "\(vj.presetIx + 1)/\(vj.presetCount)", nil) }
        let i = lk.shift ? 8 + k : k
        guard i < 15, let p = vj.current?.knobs[i] else { return ("", "", nil) }
        return (p.word.isEmpty ? p.label : p.word, VJ.fmt(vj.value(p), p), p)
    }
    @State private var dragStart: Int?
    private func knob(_ k: Int) -> some View {
        let job = knobJob(k)
        let v = Double(lk.knobs[k]) / 127
        let on = lit("knob \(k + 1)")
        return VStack(spacing: 2) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.15), lineWidth: 4)
                Circle().trim(from: 0, to: 0.75 * v).stroke(on ? lkGreen : lkCopper, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(135))
                Circle().fill(Color(white: on ? 0.32 : 0.2)).padding(6)
            }
            .frame(width: 34, height: 34)
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { d in
                    if dragStart == nil { dragStart = lk.knobs[k] }
                    lk.press("knob \(k + 1)", value: max(0, min(127, (dragStart ?? 64) - Int(d.translation.height / 1.5))))
                }
                .onEnded { _ in dragStart = nil })
            Text(job.0).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white).lineLimit(1).frame(width: 66)
            Text(job.1).font(.system(size: 9).monospacedDigit()).foregroundStyle(lkCopper).lineLimit(1)
        }
        .frame(width: 66)
        .onHover { inside in
            guard inside else { return }
            if let p = job.2 { HelpLine.shared.knob(vj.current?.knobs.firstIndex { $0?.key == p.key } ?? 0, p, source: "novation-screen", control: (lk.shift ? "Shift + " : "") + "knob \(k + 1)") }
            else if !job.0.isEmpty { LaunchkeyFace.hint("Shift + knob 8", "Visualization", "turn to step to the next or previous visualization", vj.preset) }
        }
    }

    // MARK: pads
    private func padLabel(_ i: Int) -> (String, String) {
        if i < 8 {
            guard let p = vj.current?.knobs[i] else { return ("", "") }
            return (p.word.isEmpty ? p.label : p.word, vj.isOn(p) ? "on" : "off")
        }
        let short = ["Back", "Forward", "Prev vis", "Next vis", "Pattern", "Image", "Text", rec.recording ? "STOP" : "REC"]
        return (short[i - 8], "")
    }
    private static func colour(_ c: Int) -> Color {
        switch c {
        case Launchkey.green: return lkGreen
        case Launchkey.blue: return Color(red: 0.2, green: 0.4, blue: 0.95)
        case Launchkey.white: return Color(white: 0.9)
        case Launchkey.red: return Color(red: 0.95, green: 0.2, blue: 0.2)
        default: return Color(white: 0.18)
        }
    }
    private func pad(_ i: Int) -> some View {
        _ = layers.image; _ = lib.history                                   // redraw when these change
        let c = lk.padLight(i), (title, sub) = padLabel(i), on = lit("pad \(i + 1)")
        // v22 look pass: the screen pads in the three kinds (the hardware's own lights are unchanged): parameter pads and
        // Pattern / Image / Text = SWITCH (green on, white outline off), Back .. Next vis = ACTION, REC = red while recording
        let kind: Int = i < 8 ? (sub == "on" ? 1 : 0) : (i < 12 ? 2 : (i < 15 ? (c == Launchkey.green ? 1 : 0) : (rec.recording ? 3 : 0)))
        let fill: Color = [Color.clear, Style.green, Style.action, Style.danger][kind]
        return VStack(spacing: 0) {
            Text(title).font(.system(size: 11, weight: .bold)).lineLimit(1).minimumScaleFactor(0.85)
            if !sub.isEmpty { Text(sub).font(.system(size: 11)) }
        }
        .foregroundStyle(kind == 1 ? Color.black : Color.white)
        .frame(width: 62, height: 30)
        .background(fill, in: RoundedRectangle(cornerRadius: Style.radius))
        .overlay(RoundedRectangle(cornerRadius: Style.radius).stroke(kind == 0 ? Color.white : Color.clear, lineWidth: 1))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(on ? lkCopper : .clear, lineWidth: 3))
        .scaleEffect(on ? 0.94 : 1)
        .onTapGesture { lk.press("pad \(i + 1)") }
        .onHover { inside in
            guard inside else { return }
            if i < 8, let p = vj.current?.knobs[i] { LaunchkeyFace.hint("pad \(i + 1)", (p.word.isEmpty ? p.label : p.word) + " on / off", "your change of this knob on or off (as pushing E16 knob \(i + 1))", vj.isOn(p) ? "ON" : "OFF") }
            else if i >= 8 { LaunchkeyFace.hint("pad \(i + 1)", Launchkey.bottom[i - 8], Launchkey.padWhat[i - 8]) }
        }
    }

    // MARK: keys (C3 = 48 .. C5 = 72): favourites
    private var keys: some View {
        let favs = Stage.shared.names.filter { lib.isFavourite($0) }
        let whites = (48...72).filter { ![1, 3, 6, 8, 10].contains($0 % 12) }
        let w: CGFloat = 676 / CGFloat(whites.count)
        return ZStack(alignment: .topLeading) {
            HStack(spacing: 1) {
                ForEach(whites, id: \.self) { n in key(n, favs: favs, white: true).frame(width: w - 1, height: 54) }
            }
            ForEach((48...72).filter { [1, 3, 6, 8, 10].contains($0 % 12) }, id: \.self) { n in
                let before = whites.filter { $0 < n }.count
                key(n, favs: favs, white: false).frame(width: w * 0.6, height: 32).offset(x: CGFloat(before) * w - w * 0.3)
            }
        }
        .frame(width: 676, height: 54, alignment: .topLeading)
    }
    /// v17: the keys the ear lights (C3 = 48 .. C5 = 72): one note on its own key (moved by octaves into the 25 keys), a chord's notes
    /// in the octave from middle C (60-71), its bass in the octave under it when the bass is not the root
    static func heard(_ now: PitchNow) -> Set<Int> {
        var out: Set<Int> = []
        if now.midi >= 0 {
            var m = now.midi
            while m < 48 { m += 12 }
            while m > 72 { m -= 12 }
            out.insert(m)
        } else {
            for pc in now.notes { out.insert(60 + pc) }
            if now.bass >= 0, now.bass != now.root, !now.notes.isEmpty { out.insert(48 + now.bass) }
        }
        return out
    }
    private func key(_ n: Int, favs: [String], white: Bool) -> some View {
        let i = n - 48, has = i < favs.count, down = lk.held.contains(n) || lit("key \(n)")
        let heard = LaunchkeyFace.heard(ear.now).contains(n)
        let fill = heard ? lkGreen : (down ? lkCopper : (white ? Color(white: 0.92) : Color(white: 0.12)))
        return ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 3).fill(fill)
            if heard && down { RoundedRectangle(cornerRadius: 3).stroke(lkCopper, lineWidth: 3) }     // both: he plays what is heard
            Text(has ? "\(i + 1)" : "").font(.system(size: 9, weight: .bold)).foregroundStyle(white || down || heard ? .black : .white).padding(.bottom, 3)
        }
        .onTapGesture {
            lk.press("key \(n)", value: 100)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { lk.press("key \(n)", value: 0) }
        }
        .onHover { inside in
            guard inside else { return }
            if ins.keysPlay { LaunchkeyFace.hint("key \(Launchkey.noteName(n))", "Play", "plays \(Launchkey.noteName(n)) on \(ins.current?.name ?? "the instrument (none chosen yet)")"); return }
            LaunchkeyFace.hint("key \(Launchkey.noteName(n))", "Favourite \(i + 1)", has ? "loads this favourite visualization" : "no favourite kept there (\(favs.count) kept: the heart beside the name keeps one)", has ? favs[i] : "")
        }
    }
}

/// the top bar's NOVATION button: the on-screen Launchkey shown (green) or hidden (white)
struct NovationButton: View {
    @ObservedObject var lk = Launchkey.shared
    var body: some View {
        Button { Act.run("novation.face") } label: {
            SwitchFace(text: "NOVATION", on: lk.showFace, width: 86)
        }
        .buttonStyle(.plain)
        .help("The on-screen Launchkey: every control labelled, lit when touched, clickable")
    }
}
