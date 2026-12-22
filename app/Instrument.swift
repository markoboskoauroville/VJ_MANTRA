// Instrument.swift: INSTRUMENTS played through VJ (v18, 20.12.2026). Marko: "We already have somewhere a VST host, so I can install
// VST instruments. Play them through VJ ... I will play my MIDI keyboard, and I can listen to myself playing while actually audio is
// playing. I can choose whether my playing as sound goes to the input of visualization or not."
// Strategy: the Python host (aphost / pedalboard) renders files; a live instrument is hosted HERE with AVAudioEngine + AVAudioUnit
// (Audio Unit instruments, kAudioUnitType_MusicDevice). VST3-only instruments would be a second step (not built).
//   - the list: every installed AU instrument, Apple's DLS synth first as "Built-in piano" (works on any Mac)
//   - its own engine to its own output (default: the Mac's current output, read, never changed), buffer 128 frames, latency in ms
//   - MIDI: the Launchkey's keys while KEYS PLAY THE INSTRUMENT is on (Shift + pad 8 flips it, so does the on-screen switch),
//     the on-screen keys, POST /instrument {on: [notes]}. Pads, knobs and strips keep their VJ jobs in both states.
//   - MY PLAYING FEEDS THE VISUALS: on (green) = the instrument's sound is mixed into what the visuals and the ear hear; off (white)
//     = he only hears it. A second fader: how much.
//   - the plugin's own window (its view, else Apple's generic one); PANIC; the choice and the plugin's state remembered.
// One module: other apps take this file with its panel (InstrumentPanel); the feed goes out through two closures.
import Foundation
import AVFoundation
import AudioToolbox
import CoreAudioKit
import AppKit
import SwiftUI

struct InstrumentChoice: Identifiable, Hashable {
    let id: String            // "type subtype manufacturer" as 3 four-char codes
    let name: String
    let maker: String
    let desc: AudioComponentDescription
    static func == (a: InstrumentChoice, b: InstrumentChoice) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

final class Instrument: ObservableObject {
    static let shared = Instrument()
    /// where his playing goes when it feeds (set by the app: the visuals' scope and the ear), mono samples at the given rate
    var feedOut: ((UnsafePointer<Float>, Int, Double, Float) -> Void)?

    @Published private(set) var list: [InstrumentChoice] = []
    @Published private(set) var current: InstrumentChoice?
    @Published private(set) var loading = false
    @Published private(set) var problem = ""
    @Published private(set) var latencyMs = 0.0
    @Published private(set) var level = 0.0
    @Published private(set) var sounding: Set<Int> = []
    @Published var keysPlay: Bool = UserDefaults.standard.object(forKey: "inst.keys") as? Bool ?? false { didSet { UserDefaults.standard.set(keysPlay, forKey: "inst.keys"); if !keysPlay { panic() } } }
    @Published var feeds: Bool = UserDefaults.standard.object(forKey: "inst.feeds") as? Bool ?? false { didSet { UserDefaults.standard.set(feeds, forKey: "inst.feeds") } }
    @Published var feedAmount: Double = UserDefaults.standard.object(forKey: "inst.feedAmount") as? Double ?? 0.8 { didSet { UserDefaults.standard.set(feedAmount, forKey: "inst.feedAmount") } }
    @Published var volume: Double = UserDefaults.standard.object(forKey: "inst.volume") as? Double ?? 0.8 {
        didSet { UserDefaults.standard.set(volume, forKey: "inst.volume"); engine?.mainMixerNode.outputVolume = Float(output == "none" ? 0 : volume) }
    }
    /// output device uid; "" = the Mac's current output (read at start), "none" = silent (for tests: the sound still feeds and records)
    /// v19 (strategy): silent is never where it starts: a saved 'none' (a test) comes back as the Mac's output, so he hears himself at once
    @Published private(set) var output: String = { let o = UserDefaults.standard.string(forKey: "inst.output") ?? ""; return o == "none" ? "" : o }()
    @Published var bufferFrames: Int = UserDefaults.standard.object(forKey: "inst.buffer") as? Int ?? 128

    private var engine: AVAudioEngine?
    private var unit: AVAudioUnitMIDIInstrument?
    private var window: NSWindow?
    private var recFile: AVAudioFile?
    private var recUntil = 0.0
    private var recWritten = 0
    private var recPeak: Float = 0
    private var recSumSq = 0.0
    private let q = DispatchQueue(label: "vj.instrument", qos: .userInitiated)

    // MARK: the list
    static let builtInID = "aumu dls  appl"
    static func code(_ c: OSType) -> String {
        String(bytes: [UInt8((c >> 24) & 255), UInt8((c >> 16) & 255), UInt8((c >> 8) & 255), UInt8(c & 255)], encoding: .macOSRoman) ?? "\(c)"
    }
    static func idFor(_ d: AudioComponentDescription) -> String { "\(code(d.componentType)) \(code(d.componentSubType)) \(code(d.componentManufacturer))" }
    func scan() {
        let any = AudioComponentDescription(componentType: kAudioUnitType_MusicDevice, componentSubType: 0, componentManufacturer: 0, componentFlags: 0, componentFlagsMask: 0)
        let comps = AVAudioUnitComponentManager.shared().components(matching: any)
        var out: [InstrumentChoice] = comps.map { c in
            let d = c.audioComponentDescription
            return InstrumentChoice(id: Instrument.idFor(d), name: c.name, maker: c.manufacturerName, desc: d)
        }
        out.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if let i = out.firstIndex(where: { $0.id == Instrument.builtInID }) {
            let b = out.remove(at: i)
            out.insert(InstrumentChoice(id: b.id, name: "Built-in piano", maker: "Apple (DLS synth, General MIDI)", desc: b.desc), at: 0)
        }
        list = out
    }

    // MARK: start
    func startSaved() {
        scan()
        let id = UserDefaults.standard.string(forKey: "inst.id")
        if let id, let c = list.first(where: { $0.id == id }) { load(c) }
    }
    func load(_ c: InstrumentChoice) {
        saveState()
        loading = true; problem = ""
        vlog("instrument", "loading \(c.name) (\(c.id))")
        AVAudioUnit.instantiate(with: c.desc, options: []) { [weak self] au, err in
            DispatchQueue.main.async {
                guard let self else { return }
                self.loading = false
                guard let au, let inst = au as? AVAudioUnitMIDIInstrument else {
                    self.problem = "\(c.name) would not load: \(err?.localizedDescription ?? "not an instrument")"
                    vlog("instrument", self.problem); return
                }
                self.closeWindow()
                self.unit = inst
                self.current = c
                UserDefaults.standard.set(c.id, forKey: "inst.id")
                if let data = UserDefaults.standard.data(forKey: "inst.state." + c.id),
                   let d = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] { inst.auAudioUnit.fullState = d }
                self.restart()
                vlog("instrument", "loaded \(c.name)")
            }
        }
    }
    func setOutput(_ uid: String) {
        output = uid
        UserDefaults.standard.set(uid, forKey: "inst.output")
        restart()
    }
    /// the engine again: instrument -> main mixer -> the chosen output; a tap on the instrument feeds the visuals, the ear, a record
    private func restart() {
        engine?.stop()
        if let e = engine, let u = unit, e.attachedNodes.contains(u) { u.removeTap(onBus: 0); e.detach(u) }
        engine = nil
        guard let u = unit else { return }
        let e = AVAudioEngine()
        let uid = output.isEmpty || output == "none" ? Audio.defaultOutputUID() : output
        if let dev = Audio.device(uid, input: false), let au = e.outputNode.audioUnit {
            var id = dev.id
            if AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size)) != noErr {
                problem = "the output would not open"
            }
            // the buffer of THIS app's I/O on the device (the device's default and other apps are not changed)
            var frames = UInt32(bufferFrames)
            AudioUnitSetProperty(au, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0, &frames, UInt32(MemoryLayout<UInt32>.size))
        }
        e.attach(u)
        let fmt = e.outputNode.outputFormat(forBus: 0)
        let rate = fmt.sampleRate > 0 ? fmt.sampleRate : 48000
        let stereo = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)
        e.connect(u, to: e.mainMixerNode, format: stereo)
        e.mainMixerNode.outputVolume = Float(output == "none" ? 0 : volume)
        u.installTap(onBus: 0, bufferSize: 512, format: stereo) { [weak self] buf, _ in self?.tapped(buf) }
        do { try e.start(); engine = e; measureLatency(e, rate: rate) }
        catch { problem = "the instrument's output would not start: \(error.localizedDescription)" }
    }
    private func measureLatency(_ e: AVAudioEngine, rate: Double) {
        guard let au = e.outputNode.audioUnit else { return }
        var dev = AudioDeviceID(0); var sz = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioUnitGetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &dev, &sz)
        func prop(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> UInt32 {
            var a = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
            var v: UInt32 = 0; var s = UInt32(MemoryLayout<UInt32>.size)
            AudioObjectGetPropertyData(dev, &a, 0, nil, &s, &v); return v
        }
        var frames: UInt32 = 0; sz = UInt32(MemoryLayout<UInt32>.size)
        AudioUnitGetProperty(au, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0, &frames, &sz)
        let out = prop(kAudioDevicePropertyLatency, kAudioObjectPropertyScopeOutput) + prop(kAudioDevicePropertySafetyOffset, kAudioObjectPropertyScopeOutput)
        let plugin = (unit?.auAudioUnit.latency ?? 0) * rate
        latencyMs = (Double(frames) + Double(out) + plugin) / rate * 1000
        vlog("instrument", "latency \(String(format: "%.1f", latencyMs)) ms (buffer \(frames), device \(out), plugin \(Int(plugin)) frames at \(Int(rate)))")
    }
    /// the instrument's sound, as it leaves it (before the volume)
    private func tapped(_ buf: AVAudioPCMBuffer) {
        guard let ch = buf.floatChannelData else { return }
        let n = Int(buf.frameLength), rate = buf.format.sampleRate
        let two = buf.format.channelCount > 1
        var mono = [Float](repeating: 0, count: n)
        var p: Float = 0
        for i in 0..<n { let v = two ? (ch[0][i] + ch[1][i]) * 0.5 : ch[0][i]; mono[i] = v; p = max(p, abs(v)) }
        DispatchQueue.main.async { self.level = max(self.level * 0.8, Double(p)) }
        if feeds { mono.withUnsafeBufferPointer { feedOut?($0.baseAddress!, n, rate, Float(feedAmount)) } }
        q.async {
            guard let f = self.recFile else { return }
            try? f.write(from: buf)
            self.recWritten += n
            for i in 0..<n { self.recPeak = max(self.recPeak, abs(mono[i])); self.recSumSq += Double(mono[i] * mono[i]) }
            if Double(self.recWritten) / rate >= self.recUntil { self.recFile = nil; vlog("instrument", "record done: \(self.recWritten) frames") }
        }
    }

    // MARK: notes
    func noteOn(_ n: Int, _ vel: Int = 100) {
        guard let u = unit, (0...127).contains(n) else { return }
        u.startNote(UInt8(n), withVelocity: UInt8(max(1, min(127, vel))), onChannel: 0)
        sounding.insert(n)
    }
    func noteOff(_ n: Int) {
        guard let u = unit, (0...127).contains(n) else { return }
        u.stopNote(UInt8(n), onChannel: 0)
        sounding.remove(n)
    }
    func controller(_ cc: Int, _ v: Int) { unit?.sendController(UInt8(cc), withValue: UInt8(max(0, min(127, v))), onChannel: 0) }
    /// every note off, on every channel, twice over (all notes off, all sound off, and each note by hand)
    func panic() {
        guard let u = unit else { sounding = []; return }
        for ch in 0..<16 {
            u.sendController(64, withValue: 0, onChannel: UInt8(ch))
            u.sendController(123, withValue: 0, onChannel: UInt8(ch))
            u.sendController(120, withValue: 0, onChannel: UInt8(ch))
        }
        for n in 0..<128 { u.stopNote(UInt8(n), onChannel: 0) }
        sounding = []
        vlog("instrument", "PANIC")
    }

    // MARK: its own window
    func openWindow() {
        guard let u = unit, let c = current else { return }
        if let w = window { w.makeKeyAndOrderFront(nil); return }
        u.auAudioUnit.requestViewController { [weak self] vc in
            DispatchQueue.main.async {
                guard let self else { return }
                var view: NSView? = vc?.view
                if view == nil { view = Instrument.cocoaView(u.audioUnit) }
                if view == nil { view = AUGenericView(audioUnit: u.audioUnit) }
                guard let v = view else { self.problem = "\(c.name) has no window"; return }
                let size = v.frame.size.width > 10 ? v.frame.size : (vc?.preferredContentSize ?? NSSize(width: 640, height: 420))
                let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
                w.title = "\(c.name) · VJ Mantra"
                w.isReleasedWhenClosed = false
                if let vc { w.contentViewController = vc } else { w.contentView = v }
                w.center(); w.makeKeyAndOrderFront(nil)
                self.window = w
                vlog("instrument", "window of \(c.name) open (\(Int(size.width))x\(Int(size.height)))")
            }
        }
    }
    func closeWindow() { window?.close(); window = nil }
    /// an AU v2's own Cocoa view (kAudioUnitProperty_CocoaUI)
    static func cocoaView(_ au: AudioUnit) -> NSView? {
        var size: UInt32 = 0; var w: DarwinBoolean = false
        guard AudioUnitGetPropertyInfo(au, kAudioUnitProperty_CocoaUI, kAudioUnitScope_Global, 0, &size, &w) == noErr, size > 0 else { return nil }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioUnitGetProperty(au, kAudioUnitProperty_CocoaUI, kAudioUnitScope_Global, 0, raw, &size) == noErr else { return nil }
        let info = raw.load(as: AudioUnitCocoaViewInfo.self)
        let url = info.mCocoaAUViewBundleLocation.takeUnretainedValue() as URL
        let cls = info.mCocoaAUViewClass.takeUnretainedValue() as String
        // the factory answers uiViewForAudioUnit:withSize: (AUCocoaUIBase, not visible to Swift here): called through its IMP
        let sel = NSSelectorFromString("uiViewForAudioUnit:withSize:")
        guard let b = Bundle(url: url), b.load(), let t = b.classNamed(cls) as? NSObject.Type else { return nil }
        let f = t.init()
        guard f.responds(to: sel), let imp = f.method(for: sel) else { return nil }
        typealias Make = @convention(c) (AnyObject, Selector, AudioUnit, NSSize) -> Unmanaged<NSView>?
        return unsafeBitCast(imp, to: Make.self)(f, sel, au, NSSize(width: 640, height: 420))?.takeUnretainedValue()
    }

    // MARK: state
    func saveState() {
        // as plist data: a state that is not a property list is skipped (UserDefaults would raise and quit the app)
        guard let u = unit, let c = current, let s = u.auAudioUnit.fullState,
              let data = try? PropertyListSerialization.data(fromPropertyList: s, format: .binary, options: 0) else { return }
        UserDefaults.standard.set(data, forKey: "inst.state." + c.id)
    }

    // MARK: the door
    var json: [String: Any] {
        ["list": list.map { ["id": $0.id, "name": $0.name, "maker": $0.maker] }, "current": current?.name ?? "", "current_id": current?.id ?? "",
         "loading": loading, "problem": problem, "latency_ms": (latencyMs * 10).rounded() / 10, "buffer": bufferFrames,
         "keys_play": keysPlay, "feeds": feeds, "feed_amount": feedAmount, "volume": volume, "output": output,
         "output_name": output == "none" ? "none (silent)" : (Audio.device(output.isEmpty ? Audio.defaultOutputUID() : output, input: false)?.name ?? ""),
         "sounding": Array(sounding).sorted(), "level": (level * 1000).rounded() / 1000, "window": window?.isVisible ?? false,
         "record": ["on": recFile != nil, "frames": recWritten, "peak": Double(recPeak), "rms": recWritten > 0 ? sqrt(recSumSq / Double(recWritten)) : 0]]
    }
    /// POST /instrument {scan, load: name|id|index, keys_play, feeds, feed_amount, volume, output: uid|''|'none', buffer, window: bool,
    /// on: note | [notes], off: note | [notes], velocity, cc: [n, v], panic, record: {path, seconds}}
    func route(_ b: [String: Any]) -> [String: Any] {
        if b["scan"] != nil { scan() }
        if let l = b["load"] {
            if list.isEmpty { scan() }
            var c: InstrumentChoice?
            if let i = l as? Int, list.indices.contains(i) { c = list[i] }
            else if let s = l as? String { c = list.first { $0.id == s } ?? list.first { $0.name.lowercased() == s.lowercased() } ?? list.first { $0.name.lowercased().contains(s.lowercased()) } }
            if let c { load(c) } else { return ["ok": false, "error": "no such instrument: \(l)"] }
        }
        if let v = b["keys_play"] as? Bool { keysPlay = v }
        if let v = b["feeds"] as? Bool { feeds = v }
        if let v = b["feed_amount"] as? Double { feedAmount = max(0, min(1, v)) }
        if let v = b["volume"] as? Double { volume = max(0, min(1, v)) }
        if let v = b["buffer"] as? Int, [64, 128, 256, 512].contains(v) { bufferFrames = v; UserDefaults.standard.set(v, forKey: "inst.buffer"); restart() }
        if let v = b["output"] as? String { setOutput(v) }
        if let v = b["window"] as? Bool { if v { openWindow() } else { closeWindow() } }
        let vel = b["velocity"] as? Int ?? 100
        func ints(_ x: Any?) -> [Int] { if let i = x as? Int { return [i] }; return (x as? [Int]) ?? [] }
        for n in ints(b["on"]) { noteOn(n, vel) }
        for n in ints(b["off"]) { noteOff(n) }
        if let cc = b["cc"] as? [Int], cc.count == 2 { controller(cc[0], cc[1]) }
        if b["panic"] != nil { panic() }
        if let r = b["record"] as? [String: Any], let path = r["path"] as? String, let e = engine {
            let fmt = e.mainMixerNode.inputFormat(forBus: 0)
            let st = AVAudioFormat(standardFormatWithSampleRate: fmt.sampleRate > 0 ? fmt.sampleRate : 48000, channels: 2)!
            q.sync {
                recWritten = 0; recPeak = 0; recSumSq = 0; recUntil = r["seconds"] as? Double ?? 5
                recFile = try? AVAudioFile(forWriting: URL(fileURLWithPath: path), settings: st.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            }
            if recFile == nil { return ["ok": false, "error": "cannot write \(path)"] }
        }
        var j = json; j["ok"] = true; return j
    }
}

private let iGreen = Color(red: 0x33 / 255.0, green: 0xD1 / 255.0, blue: 0x7A / 255.0)
private let iCopper = Color(red: 0.85, green: 0.52, blue: 0.25)

/// on (green) / off (white): the setup's one look for a switch
struct OnOffButton: View {
    let title: String
    let on: Bool
    var width: CGFloat? = nil          // v26: nil = as wide as the dock (a fixed 300 pushed the Instrument dock sideways)
    let act: () -> Void
    var body: some View {
        Button(action: act) {
            Text(title).font(.system(size: 12, weight: .heavy)).lineLimit(1).minimumScaleFactor(0.85)
                .padding(.horizontal, 10).frame(width: width, height: Style.control).frame(maxWidth: width == nil ? .infinity : nil)
                .background(on ? Style.green : Color.clear, in: RoundedRectangle(cornerRadius: Style.radius))
                .overlay(RoundedRectangle(cornerRadius: Style.radius).stroke(on ? Color.clear : Color.white, lineWidth: 1))
                .foregroundStyle(on ? Color.black : Color.white).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// a flat fader: a line and a filled part, no bevel
struct FlatFader: View {
    let title: String
    @Binding var value: Double
    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 11, weight: .bold)).foregroundStyle(.white.opacity(0.6)).frame(width: 70, alignment: .leading)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.white.opacity(0.15)).frame(height: 4)
                    Rectangle().fill(iCopper).frame(width: g.size.width * value, height: 4)
                    Rectangle().fill(Color.white).frame(width: 3, height: 14).offset(x: max(0, g.size.width * value - 1.5))
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { d in value = max(0, min(1, d.location.x / g.size.width)) })
            }
            .frame(height: 16)
            Text("\(Int(value * 100))").font(Style.value).foregroundStyle(Style.copper).frame(width: 30, alignment: .trailing)
        }
    }
}

/// INSTRUMENT: pick (search), its window, the keys switch, volume, output, PANIC, MY PLAYING FEEDS THE VISUALS + how much, latency
struct InstrumentPanel: View {
    @ObservedObject var ins = Instrument.shared
    @State private var query = ""
    @State private var picking = false
    @State private var outputs: [AudioDev] = []
    var body: some View {
        VStack(alignment: .leading, spacing: Style.gap) {
            HStack(spacing: Style.gap) {
                Button { if ins.list.isEmpty { ins.scan() }; picking.toggle() } label: {
                    HStack {
                        Text(ins.loading ? "loading…" : (ins.current?.name ?? "choose an instrument")).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.down").font(.system(size: 11))
                    }
                    .padding(.horizontal, 8).frame(minWidth: 120, maxWidth: .infinity).frame(height: Style.control)
                    .overlay(RoundedRectangle(cornerRadius: Style.radius).stroke(Color.white.opacity(0.3), lineWidth: 1))
                    .contentShape(Rectangle())
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .popover(isPresented: $picking) { picker }
                Button { ins.openWindow() } label: { ActionFace(text: "WINDOW") }     // v26: ACTION (does something once)
                    .buttonStyle(.plain).disabled(ins.current == nil).opacity(ins.current == nil ? 0.4 : 1).help("The instrument's own window")
                Button { ins.panic() } label: { DangerFace(text: "PANIC") }        // v26: DANGER, the only red button
                    .buttonStyle(.plain).help("Every note off now")
            }
            // v26: one state, one control: the keys switch lives on the Launchkey dock; here one line and a link to it
            Button { Dock.shared.show("launchkey") } label: {
                HStack(spacing: 4) {
                    Text("Keys:").foregroundStyle(.white.opacity(0.6))
                    Text(ins.keysPlay ? "play the instrument" : "load favourites").foregroundStyle(ins.keysPlay ? Style.green : Color.white)
                    Text("· switch on the Launchkey dock").foregroundStyle(Style.copper).underline()
                }
                .font(Style.label).lineLimit(1).minimumScaleFactor(0.85).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("The Launchkey's keys and the on-screen keys play the instrument (green) or load favourite visualizations (white). On the Launchkey: Shift + pad 8")
            FlatFader(title: "VOLUME", value: $ins.volume)
            OnOffButton(title: "MY PLAYING FEEDS THE VISUALS", on: ins.feeds) { ins.feeds.toggle() }
                .help("On (green): your instrument's sound goes into what the visuals and the ear hear. Off (white): only you hear it")
            if ins.feeds { FlatFader(title: "HOW MUCH", value: $ins.feedAmount) }
            HStack(spacing: 6) {
                Text("OUT").font(.system(size: 11, weight: .bold)).foregroundStyle(.white.opacity(0.6))
                // v29: the system pop-up was blue; the same menu with the ACTION face
                Menu {
                    Button("the Mac's output") { ins.setOutput("") }
                    ForEach(outputs) { o in Button(o.name) { ins.setOutput(o.uid) } }
                    Button("none (silent)") { ins.setOutput("none") }
                } label: {
                    ActionFace(text: ins.output == "" ? "the Mac's output" : ins.output == "none" ? "none (silent)"
                               : outputs.first { $0.uid == ins.output }?.name ?? "not connected")
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).frame(maxWidth: 220, alignment: .leading)
                Spacer(minLength: 4)
                Text(ins.latencyMs > 0 ? String(format: "%.1f ms", ins.latencyMs) : "–").font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(ins.latencyMs > 0 && ins.latencyMs < 12 ? iGreen : Color.white)
                    .help("From key to speaker: this app's buffer + the device + the plugin")
            }
            if !ins.problem.isEmpty { Text(ins.problem).font(.system(size: 11)).foregroundStyle(iCopper).lineLimit(2) }
        }
        .onAppear { outputs = Audio.devices(input: false) }
    }
    private var picker: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("search", text: $query).textFieldStyle(.roundedBorder)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(ins.list.filter { query.isEmpty || $0.name.lowercased().contains(query.lowercased()) || $0.maker.lowercased().contains(query.lowercased()) }) { c in
                        Button { ins.load(c); picking = false } label: {
                            HStack { Text(c.name).font(.system(size: 12, weight: .semibold)); Spacer(); Text(c.maker).font(.system(size: 10)).opacity(0.6) }
                                .padding(.vertical, 4).padding(.horizontal, 6).contentShape(Rectangle())
                                .background(c.id == ins.current?.id ? iGreen.opacity(0.3) : Color.clear)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(height: 280)
        }
        .padding(10).frame(width: 340)
    }
}
