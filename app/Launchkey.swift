// Launchkey.swift: the NOVATION LAUNCHKEY MINI MK4 25 as VJ Mantra's second hand (v10, 20.12.2026). Marko: "In my software Shruti box
// I develop control for keyboard ... Please build the same control to the application now called VJ. When I plug in my keyboard I
// will be able to use the keys and knobs to control the visualization."
// COPIED from SHRUTI_BOX_AND_VOICE_TRAINER (app/src/main/java/com/mantra/shrutibox/Midi.kt and MainActivity.kt, v17-v25, tested with
// his hand on 22.10.2026), Kotlin -> Swift, the same messages and the same model:
//   - every port the Launchkey sends on is opened; the keys, the pitch strip and the modulation strip (CC 1) come on the first
//     ("MIDI"), the pads and knobs in DAW mode on the second ("DAW")
//   - DAW mode on: 9F 0C 7F on its DAW port (off at quit: 9F 0C 00), as Ableton Live takes it
//   - pads in DAW mode: notes 96-103 (top row), 112-119 (bottom row); a pad's light = a note on channel 1 on the DAW port whose
//     velocity is the palette colour (0 = dark)
//   - knobs: CC 85-92 in DAW mode, CC 21-28 standalone; Shift = CC 63 (value > 0 while held)
//   - its display: F0 00 20 29 02 13, configure 04 21 41, field 0 = name, field 1 = value (06 21 n text), trigger 04 21 7F
//   - the parser: notes (a note on with velocity 0 = released), CCs and pitch bends, running status kept, real-time bytes skipped
// The CoreMIDI side is the E16's (E16Remote.swift E16Port: client, ports, the UMP words copied out inside the loop).
// THE MAP (approved by the strategy tab, m-20261220T065320-cc44; one table, `Launchkey.map`, edit it there):
//   knobs 1-8 = E16 knobs 1-8; Shift + knobs 1-7 = E16 knobs 9-15; Shift + knob 8 = visualization (as E16 knob 16)
//   top pads 1-8 = push of E16 knobs 1-8 (lit while on); bottom pads: back, forward, previous, next, pattern, image, text, REC
//   keys = favourites (the lowest key at the keyboard's normal octave = favourite 1); modulation strip = Echo; pitch strip = a spin
//   while held. Anything else: the help line says "Not mapped yet".
// Plugging it in is found by itself (CoreMIDI's setup-changed notice, and a look every 2 s while none is open). A virtual source
// whose name has "Launchkey" in it is taken the same way (tools/launchkey_virtual.py: the test without the hardware).
import Foundation
import CoreMIDI
import QuartzCore
import SwiftUI

final class Launchkey: ObservableObject {
    static let shared = Launchkey()
    @Published private(set) var connected = false
    @Published private(set) var name = ""
    @Published private(set) var shift = false
    /// the control touched last ("knob 3", "pad 12", "key 60", "mod", "pitch", "shift") and when: the emulator lights it
    @Published private(set) var lastControl = ""
    @Published private(set) var lastAt = Date.distantPast
    /// knob positions 0-127 as the hardware last sent them (the emulator draws them)
    @Published private(set) var knobs = [Int](repeating: 64, count: 8)
    @Published private(set) var mod = 0
    @Published private(set) var bend = 8192
    @Published private(set) var held: Set<Int> = []
    static var heard: [(Double, String)] = []
    /// v11: the two lines its own display shows now (the on-screen Launchkey shows the same)
    @Published private(set) var screen = ("VJ Mantra", "")
    /// v11: the on-screen Launchkey shown (NOVATION button in the top bar), kept
    @Published var showFace = UserDefaults.standard.object(forKey: "launchkey.face") as? Bool ?? true { didSet { UserDefaults.standard.set(showFace, forKey: "launchkey.face") } }

    private var client = MIDIClientRef()
    private var input = MIDIPortRef()
    private var out = MIDIPortRef()
    private var sources: [MIDIEndpointRef] = []
    private var dests: [MIDIEndpointRef] = []
    private var dawDest: MIDIEndpointRef = 0
    private var timer: Timer?
    private var visAcc = 0, visLast = -1

    // MARK: start, plug, unplug
    func start() {
        MIDIClientCreateWithBlock("VJ Mantra Launchkey" as CFString, &client) { [weak self] note in
            if note.pointee.messageID == .msgSetupChanged { DispatchQueue.main.async { self?.scan() } }
        }
        MIDIOutputPortCreate(client, "out" as CFString, &out)
        MIDIInputPortCreateWithProtocol(client, "in" as CFString, ._1_0, &input) { [weak self] list, ref in
            let port = Int(bitPattern: ref) - 1                          // 0 = the keys port, 1 = DAW
            self?.receive(list, port: port)
        }
        scan()
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.scan() }   // plug AND unplug, even without a notice
        RunLoop.main.add(t, forMode: .common); timer = t
        refreshLights()
    }
    func stop() { if connected { dawMode(false) } }

    static func name(_ e: MIDIEndpointRef) -> String {
        var s: Unmanaged<CFString>?
        MIDIObjectGetStringProperty(e, kMIDIPropertyDisplayName, &s)
        return (s?.takeRetainedValue() as String?) ?? ""
    }
    /// the Launchkey's endpoints: the DAW one is named "... DAW ..." (on Android it is simply the second port)
    private func scan() {
        var src: [(MIDIEndpointRef, String)] = [], dst: [(MIDIEndpointRef, String)] = []
        for i in 0..<MIDIGetNumberOfSources() { let e = MIDIGetSource(i), n = Launchkey.name(e); if n.localizedCaseInsensitiveContains("launchkey") { src.append((e, n)) } }
        for i in 0..<MIDIGetNumberOfDestinations() { let e = MIDIGetDestination(i), n = Launchkey.name(e); if n.localizedCaseInsensitiveContains("launchkey") { dst.append((e, n)) } }
        let newSources = src.map { $0.0 }
        if newSources == sources && !newSources.isEmpty == connected { return }
        for s in sources { MIDIPortDisconnectSource(input, s) }
        sources = newSources; dests = dst.map { $0.0 }
        for (i, s) in src.enumerated() {
            let isDaw = s.1.localizedCaseInsensitiveContains("DAW") || (i == 1 && !src.contains { $0.1.localizedCaseInsensitiveContains("DAW") })
            MIDIPortConnectSource(input, s.0, UnsafeMutableRawPointer(bitPattern: isDaw ? 2 : 1))
        }
        dawDest = dst.first { $0.1.localizedCaseInsensitiveContains("DAW") }?.0 ?? (dst.count > 1 ? dst[1].0 : dst.first?.0 ?? 0)
        let was = connected
        connected = !src.isEmpty
        name = src.first.map { $0.1.replacingOccurrences(of: " MIDI", with: "").replacingOccurrences(of: " DAW", with: "") } ?? ""
        if connected && !was {
            dawMode(true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.refreshLights(); self?.display("VJ Mantra", "Launchkey ready")
            }
        }
    }

    // MARK: sending (Midi.kt toDaw, dawMode, padColour, launchkeyText)
    private func send(_ bytes: [UInt8], to d: MIDIEndpointRef) {
        guard d != 0 else { return }
        var buffer = [UInt8](repeating: 0, count: bytes.count + 1024)
        buffer.withUnsafeMutableBytes { raw in
            let list = raw.baseAddress!.assumingMemoryBound(to: MIDIPacketList.self)
            let p = MIDIPacketListInit(list)
            _ = bytes.withUnsafeBufferPointer { MIDIPacketListAdd(list, raw.count, p, 0, bytes.count, $0.baseAddress!) }
            MIDISend(out, d, list)
        }
    }
    private func toDaw(_ b: [UInt8]) { send(b, to: dawDest) }
    func dawMode(_ on: Bool) { toDaw([0x9F, 0x0C, on ? 0x7F : 0x00]) }
    func padColour(_ note: Int, _ colour: Int) { toDaw([0x90, UInt8(note), UInt8(max(0, min(127, colour)))]) }
    /// two lines on its display, as Shruti Box writes them (to every port it listens on)
    func display(_ name: String, _ value: String) {
        screen = (name, value)
        let head: [UInt8] = [0xF0, 0x00, 0x20, 0x29, 0x02, 0x13]
        func text(_ f: UInt8, _ t: String) -> [UInt8] { head + [0x06, 0x21, f] + Array(t.unicodeScalars.filter { (0x20...0x7E).contains($0.value) }.map { UInt8($0.value) }.prefix(20)) + [0xF7] }
        let msgs = [head + [0x04, 0x21, 0x41, 0xF7], text(0, name), text(1, value), head + [0x04, 0x21, 0x7F, 0xF7]]
        for d in dests { for m in msgs { send(m, to: d) } }
    }

    // MARK: the pads' lights (palette: 0 dark, 3 white, 5 red, 21 green, 41 blue as in Shruti Box)
    static let dark = 0, white = 3, red = 5, green = 21, blue = 41
    /// what each of the 16 pads shows now (0..7 top, 8..15 bottom), the emulator draws the same
    func padLight(_ i: Int) -> Int {
        let vj = VJ.shared
        if i < 8 { guard let p = vj.current?.knobs[i] else { return Launchkey.dark }; return vj.isOn(p) ? Launchkey.green : Launchkey.blue }
        switch i - 8 {
        case 0: return Library.shared.canBack ? Launchkey.white : Launchkey.dark
        case 1: return Library.shared.canForward ? Launchkey.white : Launchkey.dark
        case 2, 3: return Launchkey.white
        case 4: return Layers.shared["pattern"].on && Layers.shared["pattern"].loaded ? Launchkey.green : Launchkey.blue
        case 5: return Layers.shared["image"].on && Layers.shared["image"].loaded ? Launchkey.green : Launchkey.blue
        case 6: return Layers.shared["text"].on && !Layers.shared["text"].text.isEmpty ? Launchkey.green : Launchkey.blue
        default: return VideoRec.shared.recording ? Launchkey.red : Launchkey.white
        }
    }
    private var sentLights = [Int](repeating: -1, count: 16)
    func refreshLights() {
        guard connected else { return }
        for i in 0..<16 {
            let c = padLight(i)
            if c != sentLights[i] { padColour(i < 8 ? 96 + i : 112 + i - 8, c); sentLights[i] = c }
        }
    }

    // MARK: receiving (Midi.kt Parser: notes, CCs, bends. CoreMIDI hands whole messages as UMP words, so no running status here)
    private func receive(_ list: UnsafePointer<MIDIEventList>, port: Int) {
        for packet in list.unsafeSequence() {
            let count = Int(packet.pointee.wordCount)
            let words: [UInt32] = withUnsafeBytes(of: packet.pointee.words) { Array($0.bindMemory(to: UInt32.self).prefix(count)) }
            for w in words where w >> 28 == 0x2 {
                let b = [UInt8((w >> 16) & 0xFF), UInt8((w >> 8) & 0xFF), UInt8(w & 0xFF)]
                DispatchQueue.main.async { self.message(b, port: max(0, min(1, port)), source: "novation") }
            }
        }
    }
    /// the same path for the hardware, the virtual test source, the API (POST /launchkey) and the on-screen Launchkey
    func message(_ b: [UInt8], port: Int, source: String) {
        guard b.count >= 3 else { return }
        Launchkey.heardTotal += 1
        Launchkey.heard.append((CACurrentMediaTime(), "p\(port) " + b.map { String(format: "%02X", $0) }.joined(separator: " ")))
        if Launchkey.heard.count > 200 { Launchkey.heard.removeFirst(Launchkey.heard.count - 200) }
        let kind = Int(b[0]) & 0xF0, d1 = Int(b[1]), d2 = Int(b[2])
        switch kind {
        case 0x90, 0x80: note(d1, kind == 0x90 ? d2 : 0, port: port, channel: Int(b[0]) & 0x0F, source: source)
        case 0xB0: cc(d1, d2, port: port, source: source)
        case 0xE0: pitch(d1 | (d2 << 7), source: source)
        default: break
        }
        refreshLights()
    }
    /// the bytes of one control as the hardware sends them (the emulator and the API use these)
    static var heardTotal = 0
    /// v16 debug layer: the virtual Launchkey's two CoreMIDI sources on this keyboard's own input port (1 = keys, 2 = DAW)
    func attachVirtual(keys: MIDIEndpointRef, daw: MIDIEndpointRef) {
        MIDIPortConnectSource(input, keys, UnsafeMutableRawPointer(bitPattern: 1))
        MIDIPortConnectSource(input, daw, UnsafeMutableRawPointer(bitPattern: 2))
    }
    func detachVirtual(keys: MIDIEndpointRef, daw: MIDIEndpointRef) { MIDIPortDisconnectSource(input, keys); MIDIPortDisconnectSource(input, daw) }
    /// the bytes and the port (0 keys, 1 DAW) one control sends, as press() builds them
    static func bytes(_ control: String, value: Int) -> ([UInt8], Int)? {
        let parts = control.split(separator: " ").map(String.init), v = UInt8(max(0, min(127, value)))
        guard parts.count == 2, let n = Int(parts[1]) else {
            if control == "shift" { return ([0xB0, 63, v], 1) }
            if control == "mod" { return ([0xB0, 1, v], 0) }
            if control == "pitch" { let p = max(0, min(16383, value)); return ([0xE0, UInt8(p & 0x7F), UInt8(p >> 7)], 0) }
            return nil
        }
        switch parts[0] {
        case "knob": return ([0xBF, UInt8(84 + n), v], 1)
        case "pad": return ([0x90, UInt8(n <= 8 ? 95 + n : 111 + n - 8), UInt8(truncatingIfNeeded: value)], 1)
        case "key": return ([value > 0 ? 0x90 : 0x80, UInt8(n), v], 0)
        default: return nil
        }
    }
    func press(_ control: String, value: Int = 127, source: String = "novation-screen") {
        let parts = control.split(separator: " ").map(String.init)
        guard parts.count == 2, let n = Int(parts[1]) else {
            if control == "shift" { message([0xB0, 63, UInt8(max(0, min(127, value)))], port: 1, source: source) }
            else if control == "mod" { message([0xB0, 1, UInt8(max(0, min(127, value)))], port: 0, source: source) }
            else if control == "pitch" { let v = max(0, min(16383, value)); message([0xE0, UInt8(v & 0x7F), UInt8(v >> 7)], port: 0, source: source) }
            return
        }
        switch parts[0] {
        case "knob": message([0xBF, UInt8(84 + n), UInt8(max(0, min(127, value)))], port: 1, source: source)
        case "pad": message([0x90, UInt8(n <= 8 ? 95 + n : 111 + n - 8), UInt8(value)], port: 1, source: source)
        case "key": message([value > 0 ? 0x90 : 0x80, UInt8(n), UInt8(max(0, min(127, value)))], port: 0, source: source)
        default: break
        }
    }

    private func touched(_ c: String) { lastControl = c; lastAt = Date() }
    private func note(_ n: Int, _ vel: Int, port: Int, channel: Int, source: String) {
        if port == 1, (96...103).contains(n) || (112...119).contains(n) {
            let i = n >= 112 ? n - 112 + 8 : n - 96
            touched("pad \(i + 1)")
            guard vel > 0 else { return }
            pad(i, source: source)
            return
        }
        let ins = Instrument.shared
        if vel > 0 { held.insert(n) } else { held.remove(n); if ins.keysPlay { ins.noteOff(n) }; return }
        touched("key \(n)")
        if ins.keysPlay, ins.current != nil { ins.noteOn(n, vel); return }      // v18: KEYS PLAY THE INSTRUMENT (Instrument.swift)
        favourite(n, source: source)
    }
    private func cc(_ c: Int, _ v: Int, port: Int, source: String) {
        switch c {
        case 63: shift = v > 0; touched("shift"); HelpLine.shared.show(device: dev(source) + " Shift", name: "Shift", what: v > 0 ? "held: knobs 1-7 are knobs 9-15, knob 8 is the visualization" : "let go: knobs 1-8 are knobs 1-8", value: v > 0 ? "held" : "")
        case 85...92, 21...28:
            let k = c >= 85 ? c - 85 : c - 21
            knobs[k] = v; touched("knob \(k + 1)")
            knob(k, v, source: source)
        case 64 where Instrument.shared.keysPlay:                      // v18: a sustain pedal goes to the instrument
            Instrument.shared.controller(64, v)
        case 1:
            mod = v; touched("mod")
            if let p = VJ.shared.current?.knobs[11] { setAbs(p, v, control: "modulation strip", source: source) }
        default:
            touched("cc \(c)")
            HelpLine.shared.show(device: dev(source), name: "Not mapped yet", what: "CC \(c) on the \(port == 1 ? "DAW" : "keys") port, value \(v)", value: "")
        }
    }
    private func dev(_ source: String) -> String { source == "novation" ? "Launchkey" : (source == "novation-screen" ? "Launchkey (screen)" : "Launchkey (API)") }

    // MARK: the map
    private func knob(_ k: Int, _ v: Int, source: String) {
        let vj = VJ.shared
        if shift && k == 7 {                                       // Shift + knob 8: the visualization, one step every 6 units of turn
            if visLast < 0 { visLast = v; return }
            visAcc += v - visLast; visLast = v
            if abs(visAcc) >= 6 {
                vj.control = "Shift + knob 8"
                vj.turn(knob: 15, steps: visAcc > 0 ? 1 : -1, source: source)
                visAcc = 0
            }
            return
        }
        visLast = -1
        let i = shift ? 8 + k : k
        guard i < 15, let p = vj.current?.knobs[i] else { return }
        setAbs(p, v, control: shift ? "Shift + knob \(k + 1)" : "knob \(k + 1)", source: source)
    }
    /// an absolute control (knob, strip): its position 0-127 is the value across the knob's range
    private func setAbs(_ p: Param, _ v: Int, control: String, source: String) {
        let vj = VJ.shared
        let x = p.lo + Double(v) / 127 * (p.hi - p.lo)
        vj.set(p, to: p.kind == "i" ? x.rounded() : x, source: source)
        vj.flash = ("\(p.label) \(VJ.fmt(vj.value(p), p))", Date())
        let i = vj.current?.knobs.firstIndex { $0?.key == p.key } ?? 0
        HelpLine.shared.knob(i, p, source: source, control: control)
        display(p.word.isEmpty ? p.label : p.word, VJ.fmt(vj.value(p), p))
    }
    private func pitch(_ v: Int, source: String) {
        bend = v; touched("pitch")
        let vj = VJ.shared
        guard let p = vj.current?.knobs[1] else { return }        // Rotate
        if abs(v - 8192) < 200 { vj.reset(p, source: "screen"); HelpLine.shared.show(device: dev(source) + " pitch strip", name: "Spin", what: "let go: the visualization's own rotation", value: ""); return }
        let amt = Double(v - 8192) / 8192 * max(abs(p.hi), abs(p.lo)) * 0.5
        let base = vj.value(p) - (vj.isOn(p) ? vj.offset[p.key] ?? 0 : 0)
        vj.set(p, to: base + amt, source: source)
        HelpLine.shared.show(device: dev(source) + " pitch strip", name: "Spin", what: "turns the picture while held, back when let go", value: VJ.fmt(vj.value(p), p))
        display("Spin", VJ.fmt(vj.value(p), p))
    }
    static let bottom = ["Back", "Forward", "Previous visualization", "Next visualization", "Pattern layer", "Image layer", "Text layer", "REC"]
    private func pad(_ i: Int, source: String) {
        let vj = VJ.shared
        if shift && (i == 0 || i == 1) {                           // v14 (strategy: two entries if free controls exist): Shift + top pads 1, 2
            let tr = Transition.shared
            if i == 0 { tr.nextKind() } else { tr.nextLength() }
            HelpLine.shared.show(device: dev(source) + " Shift + pad \(i + 1)", name: i == 0 ? "Transition" : "Transition length",
                                 what: i == 0 ? "the next kind of transition between visualizations" : "the next length: 0.5, 1, 2, 4 s (or 6, 12, 25, 50 frames)",
                                 value: i == 0 ? tr.name : tr.lengthText)
            display(i == 0 ? "Transition" : "Length", i == 0 ? tr.name : tr.lengthText)
            vj.touch(source: source)
            return
        }
        if shift && i == 7 {                                       // v18 (strategy: one free button): Shift + top pad 8 = the keys' job
            let ins = Instrument.shared
            ins.keysPlay.toggle()
            let what = ins.keysPlay ? "KEYS PLAY THE INSTRUMENT" : "KEYS LOAD FAVOURITES"
            HelpLine.shared.show(device: dev(source) + " Shift + pad 8", name: "Keys", what: "the 25 keys play the instrument or load favourite visualizations",
                                 value: what + (ins.keysPlay && ins.current == nil ? " (no instrument chosen yet: INSTRUMENT panel)" : ""))
            display("Keys", ins.keysPlay ? "play instrument" : "favourites")
            vj.touch(source: source)
            return
        }
        if i < 8 {                                                 // top row: push of E16 knobs 1-8
            vj.control = "pad \(i + 1)"
            vj.push(knob: i, source: source)
            if let p = vj.current?.knobs[i] { display(p.word.isEmpty ? p.label : p.word, vj.isOn(p) ? "ON" : "OFF") }
            return
        }
        let b = i - 8, d = dev(source) + " pad \(i + 1)"
        var value = ""
        switch b {
        case 0: value = Library.shared.walk(-1) ?? "nothing before"
        case 1: value = Library.shared.walk(1) ?? "nothing after"
        case 2: Stage.shared.preset("prev"); value = "previous"
        case 3: Stage.shared.preset("next"); value = "next"
        case 4, 5, 6:
            let k = ["pattern", "image", "text"][b - 4]
            let now = !Layers.shared[k].on
            Layers.shared.set(k, ["on": now], source: "novation")
            value = now ? "ON" : "OFF"
        default:
            if VideoRec.shared.recording { VideoRec.shared.stop(); value = "stopped" } else { value = VideoRec.shared.start().map { "not started: " + $0 } ?? "recording" }
        }
        HelpLine.shared.show(device: d, name: Launchkey.bottom[b], what: Launchkey.padWhat[b], value: value)
        display(Launchkey.bottom[b], value)
        vj.touch(source: source)
    }
    static let padWhat = ["the visualization played before", "back to the newer one", "the visualization before this one in the list",
                          "the visualization after this one in the list", "the custom pattern on / off", "the image on / off",
                          "the text on / off", "the recorder starts / stops (the recorder screen's choices)"]
    /// keys: favourites, the lowest key at the keyboard's normal octave (C3 = 48) is favourite 1
    private func favourite(_ n: Int, source: String) {
        let favs = Stage.shared.names.filter { Library.shared.isFavourite($0) }
        let i = n - 48
        let d = dev(source) + " key \(Launchkey.noteName(n))"
        guard i >= 0, i < favs.count else {
            HelpLine.shared.show(device: d, name: "Favourite \(i + 1)", what: favs.isEmpty ? "no favourites yet: the heart beside the visualization's name keeps one" : "no favourite there (\(favs.count) kept)", value: "")
            return
        }
        Stage.shared.preset(favs[i], blend: 1.5)
        HelpLine.shared.show(device: d, name: "Favourite \(i + 1)", what: "loads this favourite visualization", value: favs[i])
        display("Favourite \(i + 1)", favs[i])
        VJ.shared.touch(source: source)
    }
    static func noteName(_ n: Int) -> String {
        let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
        return names[((n % 12) + 12) % 12] + String(n / 12 - 1)
    }

    var json: [String: Any] {
        ["connected": connected, "name": name, "shift": shift, "last": lastControl,
         "help": HelpLine.shared.line.map { "\($0.device) · \($0.name): \($0.what): \($0.value)" } ?? "", "knobs": knobs, "mod": mod, "bend": bend,
         "pads": (0..<16).map { padLight($0) },
         "heard": Launchkey.heard.suffix(20).map { ["t": $0.0, "msg": $0.1] as [String: Any] }]
    }
}
