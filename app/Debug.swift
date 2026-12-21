// Debug.swift: THE DEBUGGING LAYER (v16, 20.12.2026). Marko, 20.12.2026: "From now on, in every one of my applications, you need to
// build in a debugging layer. Now we start with our VJ app. It means it can be in the background, it can be minimized, and you can
// test everything and debug it." The rule and its seven parts: MANTRA_MANIFEST modules/debug-layer.md. Everything here answers on
// the API door (127.0.0.1:8977, Api.swift) under /debug/..., also while the window is minimized or behind others:
//   1. the door: Api.swift answers /debug/health and /debug/log from its own queue; every other route waits for the main thread at
//      most a few seconds and otherwise answers "main thread busy N s" (Heart: a main-thread heartbeat, a watchdog thread logs hangs)
//   2. GET /debug/state: everything the window shows and the values behind it, version, build, uptime, windows
//   3. POST /debug/do {action, ...}: every button, knob, menu item and key through Act, the SAME function the on-screen control calls
//   4. GET /debug/shot?what=window|stage|<panel>: drawn offscreen to a PNG (never a picture of the display), also minimized
//   5. GET /debug/log?after=N&wait=s: a ring of 4000 lines + ~/Library/Logs/VJ Mantra/vjmantra.log; GET /debug/timing
//   6. POST /debug/selftest: the app's own checks, pass / fail each (tools/vjmantra test calls it)
//   7. POST /debug/virtual {e16, launchkey}: CoreMIDI virtual sources wired into the app's own MIDI inputs (the hardware path)
import AppKit
import SwiftUI
import CoreMIDI
import QuartzCore

// MARK: - 5. the log
final class DebugLog {
    static let shared = DebugLog()
    struct Entry { let n: Int; let t: Double; let kind: String; let place: String; let text: String
        var json: [String: Any] { ["n": n, "t": t, "time": DebugLog.stamp(t), "kind": kind, "place": place, "text": text] } }
    private let cond = NSCondition()
    private var ring: [Entry] = []
    private var next = 1
    private let fileQ = DispatchQueue(label: "vjmantra.log.file")
    private var handle: FileHandle?
    let dir = NSString(string: "~/Library/Logs/VJ Mantra").expandingTildeInPath
    var path: String { dir + "/vjmantra.log" }
    private(set) var written = 0

    init() {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if let a = try? FileManager.default.attributesOfItem(atPath: path), (a[.size] as? Int ?? 0) > 8 << 20 {
            try? FileManager.default.removeItem(atPath: path + ".1"); try? FileManager.default.moveItem(atPath: path, toPath: path + ".1")
        }
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        handle = FileHandle(forWritingAtPath: path); handle?.seekToEndOfFile()
    }
    static func stamp(_ t: Double) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"; return f.string(from: Date(timeIntervalSince1970: t))
    }
    func add(_ kind: String, _ text: String, place: String) {
        cond.lock()
        let e = Entry(n: next, t: Date().timeIntervalSince1970, kind: kind, place: place, text: text)
        next += 1; ring.append(e); if ring.count > 4000 { ring.removeFirst(ring.count - 4000) }
        cond.broadcast(); cond.unlock()
        fileQ.async { [weak self] in
            guard let self else { return }
            let line = "\(DebugLog.stamp(e.t)) #\(e.n) [\(e.kind)] \(e.place): \(e.text)\n"
            self.handle?.write(Data(line.utf8)); self.written += 1
        }
    }
    /// the lines after n (kind: only those kinds, comma separated); wait: hold the answer up to that many seconds for a new line
    func since(_ n: Int, kinds: Set<String>? = nil, wait: Double = 0, limit: Int = 500) -> (last: Int, lines: [[String: Any]]) {
        cond.lock(); defer { cond.unlock() }
        func pick() -> [Entry] { ring.filter { $0.n > n && (kinds == nil || kinds!.contains($0.kind)) } }
        var got = pick()
        let until = Date().addingTimeInterval(min(wait, 30))
        while got.isEmpty && wait > 0 && Date() < until { _ = cond.wait(until: until); got = pick() }
        return (next - 1, got.suffix(limit).map { $0.json })
    }
    var count: Int { cond.lock(); defer { cond.unlock() }; return next - 1 }
}
/// one line in the debug log: vlog("preset", "loaded X") (the place = file:line of the caller)
func vlog(_ kind: String, _ text: String, file: String = #fileID, line: Int = #line) {
    DebugLog.shared.add(kind, text, place: "\((file as NSString).lastPathComponent):\(line)")
}

// MARK: - 1. the heartbeat: the door says "main thread busy N s" when the main thread hangs
enum Heart {
    private static let lock = NSLock()
    private static var _beat = CACurrentMediaTime()
    private static var hangFrom: Double?
    private(set) static var hangs = 0
    private(set) static var longest = 0.0
    static var beat: Double { lock.lock(); defer { lock.unlock() }; return _beat }
    /// seconds since the main thread last ran its heartbeat (0.1 s when all is well)
    static var age: Double { CACurrentMediaTime() - beat }
    static func start() {
        let t = Timer(timeInterval: 0.1, repeats: true) { _ in lock.lock(); _beat = CACurrentMediaTime(); lock.unlock() }
        RunLoop.main.add(t, forMode: .common)
        Thread.detachNewThread {
            var told = 0
            while true {
                Thread.sleep(forTimeInterval: 0.25)
                let a = age
                if a > 0.5 {
                    if hangFrom == nil { hangFrom = CACurrentMediaTime() - a; told = 0 }
                    if Int(a) >= 2 && Int(a) > told { told = Int(a); DebugLog.shared.add("hang", "main thread busy \(Int(a)) s", place: "Debug.swift:watchdog") }
                } else if let f = hangFrom {
                    let d = CACurrentMediaTime() - f - a
                    hangFrom = nil; hangs += 1; longest = max(longest, d)
                    DebugLog.shared.add("hang", String(format: "main thread was busy %.2f s", d), place: "Debug.swift:watchdog")
                }
            }
        }
    }
}

// MARK: - 3. every action a hand can do: the on-screen controls call these same functions
enum Act {
    struct A { let name: String; let args: String; let control: String; let run: ([String: Any]) -> Any? }
    static func num(_ x: Any?) -> Double? { (x as? NSNumber)?.doubleValue ?? (x as? String).flatMap(Double.init) }
    static func int(_ x: Any?) -> Int? { num(x).map { Int($0) } }
    static func flag(_ x: Any?, _ now: Bool) -> Bool { (x as? Bool) ?? (x as? NSNumber)?.boolValue ?? !now }
    static func param(_ b: [String: Any]) -> Param? {
        let vj = VJ.shared
        if let id = b["id"] as? String {
            if let p = vj.params[id] { return p }
            return vj.current?.knobs.compactMap { $0 }.first { $0.label.lowercased() == id.lowercased() || $0.word.lowercased() == id.lowercased() }
        }
        if let k = int(b["knob"]), (1...15).contains(k) { return vj.current?.knobs[k - 1] }
        return nil
    }
    static func window() -> NSWindow? { Debug.mainWindow }

    static let all: [A] = [
        A(name: "preset.next", args: "", control: "top bar >") { _ in Stage.shared.preset("next"); return nil },
        A(name: "preset.prev", args: "", control: "top bar <") { _ in Stage.shared.preset("prev"); return nil },
        A(name: "preset.load", args: "name | index, blend?", control: "the visualization menu") { b in
            let bl = Act.num(b["blend"]) ?? 2
            if let i = Act.int(b["index"]) { Stage.shared.preset(String(i), blend: bl) } else if let n = b["name"] as? String { Stage.shared.preset(n, blend: bl) }
            else { return "name or index?" }; return nil },
        A(name: "search.open", args: "", control: "top bar magnifier, ⌘F, E16 knob 16 push") { _ in UIState.shared.open(); return nil },
        A(name: "search.close", args: "", control: "Esc in the search") { _ in UIState.shared.close(); return nil },
        A(name: "search.load", args: "", control: "Return in the search") { _ in if UIState.shared.search { UIState.shared.load() }; return nil },
        A(name: "search.move", args: "n", control: "arrows in the search") { b in let u = UIState.shared; if !u.search { u.open() }; u.move(by: Act.int(b["n"]) ?? 1); return nil },
        A(name: "search.query", args: "q", control: "the search field") { b in let u = UIState.shared; if !u.search { u.open() }; u.query = b["q"] as? String ?? ""; u.filtered(); return nil },
        A(name: "history.back", args: "", control: "top bar history <") { _ in Library.shared.walk(-1) },
        A(name: "history.forward", args: "", control: "top bar history >") { _ in Library.shared.walk(1) },
        A(name: "favourite.toggle", args: "name?", control: "the heart") { b in Library.shared.toggleFavourite((b["name"] as? String) ?? VJ.shared.preset); return nil },
        A(name: "ear.on", args: "on?", control: "NOW PLAYING LISTENING") { b in Ear.shared.on = Act.flag(b["on"], Ear.shared.on); return Ear.shared.on },
        A(name: "blocks.fold", args: "id, on?", control: "a panel's chevron") { b in
            guard let id = b["id"] as? String else { return "id?" }
            Blocks.shared.fold(id, b["on"] as? Bool); return Blocks.shared.folded.contains(id) },
        A(name: "instrument.keys", args: "on?", control: "KEYS PLAY THE INSTRUMENT, Launchkey Shift + pad 8") { b in Instrument.shared.keysPlay = Act.flag(b["on"], Instrument.shared.keysPlay); return Instrument.shared.keysPlay },
        A(name: "instrument.feeds", args: "on?", control: "MY PLAYING FEEDS THE VISUALS") { b in Instrument.shared.feeds = Act.flag(b["on"], Instrument.shared.feeds); return Instrument.shared.feeds },
        A(name: "instrument.panic", args: "", control: "INSTRUMENT PANIC") { _ in Instrument.shared.panic(); return nil },
        A(name: "instrument.window", args: "", control: "INSTRUMENT WINDOW") { _ in Instrument.shared.openWindow(); return nil },
        A(name: "instrument", args: "any POST /instrument body", control: "INSTRUMENT panel") { b in Instrument.shared.route(b) },
        A(name: "blocks.shown", args: "on?", control: "the panels column") { b in Blocks.shared.shown = Act.flag(b["on"], Blocks.shared.shown); return Blocks.shared.shown },
        A(name: "live", args: "on?", control: "top bar LIVE") { b in Stage.shared.setLive(Act.flag(b["on"], Stage.shared.live)); return Stage.shared.live },
        A(name: "gang.screen", args: "on?", control: "top bar GANG") { b in Gang.shared.screen = Act.flag(b["on"], Gang.shared.screen); return Gang.shared.screen },
        A(name: "gang.play", args: "", control: "GANG screen play") { _ in Gang.shared.togglePlay(); return nil },
        A(name: "gang.ganged", args: "on?", control: "GANG screen GANG") { b in Gang.shared.ganged = Act.flag(b["on"], Gang.shared.ganged); return Gang.shared.ganged },
        A(name: "gang.mark_in", args: "", control: "GANG screen MARK IN") { _ in Gang.shared.markIn(); return nil },
        A(name: "gang.mark_out", args: "", control: "GANG screen MARK OUT") { _ in Gang.shared.markOut(); return nil },
        A(name: "gang.clear_marks", args: "", control: "GANG screen CLEAR") { _ in Gang.shared.clearMarks(); return nil },
        A(name: "gang", args: "any POST /gang body", control: "GANG screen") { b in Gang.shared.route(b) },
        A(name: "rec.panel", args: "on?", control: "top bar REC (opens the recorder screen)") { b in UIState.shared.recOpen = Act.flag(b["on"], UIState.shared.recOpen); return UIState.shared.recOpen },
        A(name: "rec.toggle", args: "", control: "the recorder screen's REC, GANG screen REC") { _ in VideoRec.shared.toggle() },
        A(name: "rec", args: "any POST /record body", control: "the recorder screen's choices") { b in VideoRec.shared.route(b) },
        A(name: "clean.toggle", args: "", control: "GANG screen RENDER CLEAN TAKE") { _ in CleanRender.shared.toggle(VideoRec.shared.lastTake) },
        A(name: "layers.panel", args: "on?", control: "top bar LAYERS") { b in UIState.shared.layersOpen = Act.flag(b["on"], UIState.shared.layersOpen); return UIState.shared.layersOpen },
        A(name: "layers", args: "{layer, on?, way?, size?, ...} (POST /layers)", control: "the layers panel") { b in Layers.shared.route("POST", "/layers", b) },
        A(name: "novation.face", args: "on?", control: "top bar NOVATION, the x on the on-screen Launchkey") { b in Launchkey.shared.showFace = Act.flag(b["on"], Launchkey.shared.showFace); return Launchkey.shared.showFace },
        A(name: "skin", args: "id?", control: "top bar SKIN") { b in
            let s = SkinStore.shared
            if let id = b["id"] as? String, let k = SkinID.allCases.first(where: { $0.rawValue.lowercased() == id.lowercased() }) { s.id = k }
            else { let all = SkinID.allCases; let i = all.firstIndex(of: s.id) ?? 0; s.id = all[(i + 1) % all.count] }
            return s.id.rawValue },
        A(name: "transition", args: "{kind?, len?, unit?, dir?, ...} (POST /transition)", control: "the TRANSITION control") { b in Transition.shared.route(b) },
        A(name: "knob.turn", args: "knob 1-16, steps", control: "the on-screen E16 (drag, wheel)") { b in
            guard let k = Act.int(b["knob"]), (1...16).contains(k) else { return "knob 1-16?" }
            VJ.shared.turn(knob: k - 1, steps: Act.int(b["steps"]) ?? 1, source: "screen"); return nil },
        A(name: "knob.push", args: "knob 1-16", control: "the on-screen E16 (click)") { b in
            guard let k = Act.int(b["knob"]), (1...16).contains(k) else { return "knob 1-16?" }
            VJ.shared.push(knob: k - 1, source: "screen"); return nil },
        A(name: "knob.reset", args: "knob 1-15 | id", control: "the on-screen E16 (double click)") { b in
            guard let p = Act.param(b) else { return "knob?" }; VJ.shared.reset(p, source: "screen"); return nil },
        A(name: "knob.set", args: "knob 1-15 | id, value", control: "(API /set)") { b in
            guard let p = Act.param(b), let v = Act.num(b["value"]) else { return "knob and value?" }; VJ.shared.set(p, to: v, source: "api"); return nil },
        A(name: "e16.turn", args: "knob 1-16, steps", control: "the E16 hardware (virtual E16 when on, else the injection path)") { b in
            guard let k = Act.int(b["knob"]), (1...16).contains(k) else { return "knob 1-16?" }
            let s = Act.int(b["steps"]) ?? 1
            let v = UInt8(s >= 0 ? min(63, s) : 128 + max(-63, s))
            Virtual.shared.e16([0xB0, UInt8(k), v]); return nil },
        A(name: "e16.push", args: "knob 1-16", control: "the E16 hardware") { b in
            guard let k = Act.int(b["knob"]), (1...16).contains(k) else { return "knob 1-16?" }
            Virtual.shared.e16([0x90, UInt8(k - 1), 127]); Virtual.shared.e16([0x80, UInt8(k - 1), 0]); return nil },
        A(name: "launchkey.press", args: "control ('knob 3'|'pad 12'|'key 60'|'shift'|'mod'|'pitch'), value?", control: "the Launchkey hardware / the on-screen Launchkey") { b in
            guard let c = b["control"] as? String else { return "control?" }
            Virtual.shared.launchkey(c, value: Act.int(b["value"]) ?? 127); return Launchkey.shared.json },
        A(name: "launchkey.bytes", args: "bytes [..], port 0 keys | 1 DAW", control: "the Launchkey hardware") { b in
            guard let bs = b["bytes"] as? [NSNumber] else { return "bytes?" }
            Virtual.shared.launchkeyBytes(bs.map { UInt8(truncatingIfNeeded: $0.intValue) }, port: Act.int(b["port"]) ?? 1); return nil },
        A(name: "window.minimize", args: "", control: "the yellow button") { _ in Act.window()?.miniaturize(nil); return nil },
        A(name: "window.restore", args: "", control: "the Dock icon") { _ in Act.window()?.deminiaturize(nil); return nil },
    ] + Dock.actions                                         // v20: dock.* (Dock.swift)
    static func find(_ n: String) -> A? { all.first { $0.name == n } }
    /// the on-screen controls call this (the same function the door calls); it logs who did what
    @discardableResult
    static func run(_ name: String, _ b: [String: Any] = [:], from: String = "screen") -> Any? {
        guard let a = find(name) else { vlog("error", "no action \(name)"); return "no such action" }
        let r = a.run(b)
        vlog("do", "\(from): \(name)\(b.isEmpty ? "" : " \(b.filter { $0.key != "action" })")")
        return r
    }
}

// MARK: - 7. hardware stand-ins: CoreMIDI virtual sources wired into the app's own inputs
final class Virtual {
    static let shared = Virtual()
    private var client = MIDIClientRef()
    private var e16In = MIDIPortRef()
    private(set) var e16Src: MIDIEndpointRef = 0
    private(set) var lkKeys: MIDIEndpointRef = 0
    private(set) var lkDaw: MIDIEndpointRef = 0
    private var made = false
    var e16On: Bool { e16Src != 0 }
    var launchkeyOn: Bool { lkDaw != 0 }
    private(set) var sentE16 = 0, sentLaunchkey = 0

    private func make() {
        if made { return }
        made = true
        MIDIClientCreateWithBlock("VJ Mantra debug" as CFString, &client, nil)
        MIDIInputPortCreateWithProtocol(client, "virtual e16 in" as CFString, ._1_0, &e16In) { list, _ in
            for packet in list.unsafeSequence() {
                let count = Int(packet.pointee.wordCount)
                let words: [UInt32] = withUnsafeBytes(of: packet.pointee.words) { Array($0.bindMemory(to: UInt32.self).prefix(count)) }
                for w in words where w >> 28 == 0x2 {
                    let b = [UInt8((w >> 16) & 0xFF), UInt8((w >> 8) & 0xFF), UInt8(w & 0xFF)]
                    DispatchQueue.main.async { E16Link.shared.virtualHeard(b) }
                }
            }
        }
    }
    func setE16(_ on: Bool) {
        make()
        if on && e16Src == 0 {
            MIDISourceCreateWithProtocol(client, "VJ Mantra virtual E16" as CFString, ._1_0, &e16Src)
            MIDIPortConnectSource(e16In, e16Src, nil)
            vlog("virtual", "virtual E16 on (a CoreMIDI source wired into the E16 input path)")
        } else if !on && e16Src != 0 {
            MIDIPortDisconnectSource(e16In, e16Src); MIDIEndpointDispose(e16Src); e16Src = 0
            vlog("virtual", "virtual E16 off")
        }
    }
    func setLaunchkey(_ on: Bool) {
        make()
        if on && lkDaw == 0 {
            MIDISourceCreateWithProtocol(client, "VJ Mantra virtual Novation keys" as CFString, ._1_0, &lkKeys)
            MIDISourceCreateWithProtocol(client, "VJ Mantra virtual Novation DAW" as CFString, ._1_0, &lkDaw)
            Launchkey.shared.attachVirtual(keys: lkKeys, daw: lkDaw)
            vlog("virtual", "virtual Launchkey on (two CoreMIDI sources wired into the Launchkey's own input port)")
        } else if !on && lkDaw != 0 {
            Launchkey.shared.detachVirtual(keys: lkKeys, daw: lkDaw)
            MIDIEndpointDispose(lkKeys); MIDIEndpointDispose(lkDaw); lkKeys = 0; lkDaw = 0
            vlog("virtual", "virtual Launchkey off")
        }
    }
    /// one MIDI 1.0 message out of a virtual source (it arrives at the app's input through CoreMIDI like the hardware's)
    private func emit(_ src: MIDIEndpointRef, _ b: [UInt8]) {
        guard b.count >= 3 else { return }
        var list = MIDIEventList()
        var w: UInt32 = (0x2 << 28) | (UInt32(b[0]) << 16) | (UInt32(b[1]) << 8) | UInt32(b[2])
        withUnsafeMutablePointer(to: &list) { lp in
            let pk = MIDIEventListInit(lp, ._1_0)
            _ = MIDIEventListAdd(lp, MemoryLayout<MIDIEventList>.size, pk, 0, 1, &w)
            _ = MIDIReceivedEventList(src, lp)
        }
    }
    /// an E16 message: through the virtual E16 when on, else the injection path (E16Link.inject)
    func e16(_ b: [UInt8]) {
        if e16On { emit(e16Src, b); sentE16 += 1 } else if b[0] & 0xF0 != 0x80 { E16Link.shared.inject(b) }
    }
    func launchkeyBytes(_ b: [UInt8], port: Int) {
        if launchkeyOn { emit(port == 0 ? lkKeys : lkDaw, b); sentLaunchkey += 1 }
        else { Launchkey.shared.message(b, port: port, source: "novation-api") }
    }
    func launchkey(_ control: String, value: Int) {
        guard let (b, port) = Launchkey.bytes(control, value: value) else { return }
        launchkeyBytes(b, port: port)
    }
    var json: [String: Any] {
        ["e16": ["on": e16On, "source": e16On ? "VJ Mantra virtual E16" : "", "sent": sentE16, "shows": E16Link.shared.json],
         "launchkey": ["on": launchkeyOn, "sources": launchkeyOn ? ["VJ Mantra virtual Novation keys", "VJ Mantra virtual Novation DAW"] : [],
                       "sent": sentLaunchkey, "shows": Launchkey.shared.json],
         "only_hands": "the real devices' LEDs, OLED, pad colours and display, and the feel of the knobs: only his hands and eyes test those"]
    }
}

// MARK: - the panels (the door shoots each; the docks of the next version are built on this list)
enum Panels {
    struct P { let id: String; let title: String; let width: CGFloat?; let make: () -> AnyView }
    static let all: [P] = [
        P(id: "topbar", title: "Top bar", width: 1440) { AnyView(TopBar()) },
        P(id: "transition", title: "Transition", width: nil) { AnyView(TransitionBar()) },
        P(id: "help", title: "Help line", width: 900) { AnyView(HelpLineView()) },
        P(id: "e16", title: "Virtual E16", width: nil) { AnyView(E16Face()) },
        P(id: "launchkey", title: "Launchkey", width: nil) { AnyView(LaunchkeyFace()) },
        P(id: "layers", title: "Layers", width: 380) { AnyView(LayersPanel()) },
        P(id: "recorder", title: "Recorder", width: 420) { AnyView(RecorderPanel()) },
        P(id: "gang", title: "Gang source / record", width: 1440) { AnyView(GangScreen().frame(height: 700)) },
        P(id: "nowplaying", title: "Now playing (v17)", width: nil) { AnyView(NowPlayingPanel().frame(width: 310).padding(10)) },
        P(id: "instrument", title: "Instrument (v18)", width: nil) { AnyView(InstrumentPanel().frame(width: 310).padding(10)) },
        P(id: "blocks", title: "Panels column (v17)", width: nil) { AnyView(BlockColumn()) },
        P(id: "presets", title: "Presets (v21)", width: nil) { AnyView(PresetBar().padding(12)) },
        P(id: "sound", title: "Sound (v21)", width: nil) { AnyView(SoundBar().padding(12)) },
        P(id: "switches", title: "Switches (v21)", width: nil) { AnyView(SwitchBar().padding(12)) },
        P(id: "debugdock", title: "Debug dock (v21)", width: 420) { AnyView(DebugDockView().padding(12)) },
    ]
}

// MARK: - 4. the picture without the screen
enum Shot {
    /// a bitmap of a view drawn by AppKit itself (cacheDisplay), never the display
    static func cache(_ v: NSView) -> NSBitmapImageRep? {
        guard v.bounds.width > 1, v.bounds.height > 1, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return nil }
        v.cacheDisplay(in: v.bounds, to: rep)
        return rep
    }
    /// a panel alone, in a window that is never shown (also when the app is minimized or hidden)
    static func panel(_ p: Panels.P, done: @escaping (NSBitmapImageRep?) -> Void) {
        let host = NSHostingView(rootView: p.make().environment(\.colorScheme, .dark).padding(8).background(Color(white: 0.04)))
        var size = host.fittingSize
        if let w = p.width { host.frame.size.width = w; size = NSSize(width: w, height: host.fittingSize.height) }
        size.width = max(40, min(3000, size.width)); size.height = max(20, min(2000, size.height))
        host.frame = NSRect(origin: .zero, size: size)
        let w = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = host
        host.layoutSubtreeIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            let rep = cache(host)
            w.contentView = nil; w.close()
            done(rep)
        }
    }
    /// the stage's own picture: the page copies its canvas right after the next frame it draws (Stage.requestShot)
    static func stage(done: @escaping (NSImage?) -> Void) { Stage.shared.requestShot(done) }
    /// the whole window: the stage's frame where the stage sits, the window's views drawn by AppKit over it
    static func window(done: @escaping (NSBitmapImageRep?, [String: Any]) -> Void) {
        guard let w = Debug.mainWindow, let cv = w.contentView else { done(nil, ["error": "no window"]); return }
        stage { img in
            let wasFaded = UIState.shared.faded
            UIState.shared.shotClear = true                      // the black under the stage goes see-through for one drawing
            UIState.shared.wake = Date()                         // the floating controls as when the mouse moves (they fade at rest)
            Stage.shared.home?.layer?.backgroundColor = NSColor.clear.cgColor
            DispatchQueue.main.asyncAfter(deadline: .now() + (wasFaded ? 0.75 : 0.12)) {
                cv.layoutSubtreeIfNeeded()
                let top = cache(cv)
                UIState.shared.shotClear = false
                Stage.shared.home?.layer?.backgroundColor = NSColor.black.cgColor
                guard let top else { done(nil, ["error": "the window drew nothing"]); return }
                let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: top.pixelsWide, pixelsHigh: top.pixelsHigh, bitsPerSample: 8,
                                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                out.size = cv.bounds.size
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
                NSColor.black.setFill(); NSRect(origin: .zero, size: cv.bounds.size).fill()
                var stageRect = NSRect.zero
                if let img, let h = Stage.shared.home, h.window === w, !Stage.shared.live {
                    var r = h.convert(h.bounds, to: cv)
                    if cv.isFlipped { r.origin.y = cv.bounds.height - r.origin.y - r.height }
                    stageRect = r
                    img.draw(in: r)
                }
                top.draw(in: NSRect(origin: .zero, size: cv.bounds.size))
                NSGraphicsContext.restoreGraphicsState()
                done(out, ["stage_in": img != nil, "stage_rect": [stageRect.minX, stageRect.minY, stageRect.width, stageRect.height],
                           "minimized": w.isMiniaturized, "visible": w.isVisible])
            }
        }
    }
    /// how much picture: the share of sampled pixels that are not near-black, and how many distinct colours (a blank PNG = 0)
    static func measure(_ r: NSBitmapImageRep) -> [String: Any] {
        var lit = 0, n = 0, colours = Set<Int>()
        let sx = max(1, r.pixelsWide / 64), sy = max(1, r.pixelsHigh / 48)
        for y in stride(from: 0, to: r.pixelsHigh, by: sy) { for x in stride(from: 0, to: r.pixelsWide, by: sx) {
            guard let c = r.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
            n += 1
            if c.redComponent + c.greenComponent + c.blueComponent > 0.12 && c.alphaComponent > 0.1 { lit += 1 }
            colours.insert(Int(c.redComponent * 15) << 8 | Int(c.greenComponent * 15) << 4 | Int(c.blueComponent * 15))
        } }
        return ["w": r.pixelsWide, "h": r.pixelsHigh, "lit": n > 0 ? Double(lit) / Double(n) : 0, "colours": colours.count,
                "blank": lit == 0 || colours.count < 2]
    }
    static func save(_ r: NSBitmapImageRep, _ name: String, to: String?) -> (String, Data)? {
        guard let png = r.representation(using: .png, properties: [:]) else { return nil }
        let dir = DebugLog.shared.dir + "/shots"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let path = to.map { ($0 as NSString).expandingTildeInPath } ?? "\(dir)/\(f.string(from: Date()))-\(name).png"
        try? png.write(to: URL(fileURLWithPath: path))
        return (path, png)
    }
}

// MARK: - the routes
final class Debug {
    static let shared = Debug()
    let started = Date()
    static var mainWindow: NSWindow? {
        NSApp.windows.first { !($0 is NSPanel) && $0.styleMask.contains(.titled) && $0.title.hasPrefix("VJ Mantra") }   // v22: any width
            ?? NSApp.windows.first { !($0 is NSPanel) && $0.styleMask.contains(.titled) && $0.frame.width >= 600 }
    }
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "VJBuild") as? String ?? "" }
    struct Reply { var code: Int; var body: Data; var type: String = "application/json" }
    static func json(_ o: [String: Any], _ code: Int = 200) -> Reply {
        // every value made JSON-safe first: one Swift value JSONSerialization cannot write raised an ObjC exception and quit the app (v16)
        Reply(code: code, body: (try? JSONSerialization.data(withJSONObject: clean(o), options: [.sortedKeys, .prettyPrinted, .fragmentsAllowed])) ?? Data("{}".utf8))
    }
    static func clean(_ x: Any) -> Any {
        switch x {
        case let d as [String: Any]: return d.mapValues { clean($0) }
        case let a as [Any]: return a.map { clean($0) }
        case let s as String: return s
        case let n as NSNumber: return n.doubleValue.isFinite ? n : NSNull()
        case is NSNull: return x
        default:
            let m = Mirror(reflecting: x)
            if m.displayStyle == .optional { return m.children.first.map { clean($0.value) } ?? NSNull() }
            return "\(x)"
        }
    }

    static let routes: [String: String] = [
        "GET /debug": "this list",
        "GET /debug/health": "answered from the door's own thread, never waits: pid, uptime, main_busy_s (how long the main thread has not answered)",
        "GET /debug/state": "everything the window shows and the values behind it (the whole GET /state plus windows, panels, transition, gang, recorder, help line, virtual devices, timing)",
        "GET /debug/actions": "every action a hand can do: name, arguments, the on-screen control that calls the same function",
        "POST /debug/do": "{action: 'preset.next', ...arguments}: the same function as the on-screen control (GET /debug/actions)",
        "GET /debug/shot": "?what=window|stage|topbar|transition|help|e16|launchkey|layers|recorder|gang &raw=1 (the PNG itself) &save=path: drawn offscreen, also minimized; answers path, size, how much is lit",
        "GET /debug/log": "?after=N &kind=do,hang,error &wait=seconds (hold until a new line, at most 30): the ring of the last 4000 lines; the file ~/Library/Logs/VJ Mantra/vjmantra.log",
        "GET /debug/timing": "frame time (tick ms mean / p95 / max), ticks skipped (a frame not drawn because the last was still running), fps, recorder written / dropped, MIDI in / out counts, main-thread hangs",
        "POST /debug/selftest": "{only?: [names]}: the app's own checks, pass / fail each, also minimized (tools/vjmantra test)",
        "GET /debug/virtual": "the virtual E16 and Launchkey: on, what they sent, what the app shows them",
        "POST /debug/virtual": "{e16?: bool, launchkey?: bool}: CoreMIDI virtual sources wired into the app's own MIDI inputs (the hardware path)",
        "POST /debug/hang": "{seconds: 1-10}: holds the main thread on purpose (proves the 'main thread busy' answer)",
        "POST /debug/mark": "{text}: one line in the log from a tester",
    ]

    func health() -> [String: Any] {
        ["ok": true, "app": APP_NAME, "version": VERSION, "build": Debug.build, "pid": ProcessInfo.processInfo.processIdentifier,
         "uptime_s": Int(Date().timeIntervalSince(started)), "main_busy_s": (Heart.age * 100).rounded() / 100,
         "main_ok": Heart.age < 0.5, "hangs": Heart.hangs, "longest_hang_s": (Heart.longest * 100).rounded() / 100, "log_lines": DebugLog.shared.count]
    }
    /// answered on the door's own queue (never waits for the main thread)
    func offMain(_ r: Api.Req) -> Reply? {
        switch (r.method, r.path) {
        case ("GET", "/debug/health"): return Debug.json(health())
        case ("GET", "/debug/log"):
            let after = Int(r.query["after"] ?? "") ?? max(0, DebugLog.shared.count - 100)
            let kinds = r.query["kind"].map { Set($0.split(separator: ",").map(String.init)) }
            let (last, lines) = DebugLog.shared.since(after, kinds: kinds, wait: Double(r.query["wait"] ?? "") ?? 0)
            return Debug.json(["ok": true, "last": last, "lines": lines, "file": DebugLog.shared.path])
        default: return nil
        }
    }
    /// how long the door waits for the main thread on this route
    static func patience(_ r: Api.Req) -> Double {
        switch r.path { case "/debug/selftest": return 120; case "/debug/shot": return 15; case "/debug/hang": return 1; default: return 4 }
    }

    func timing() -> [String: Any] {
        var j = Stage.shared.timing
        j["recorder"] = ["written": VideoRec.shared.json["written"] ?? 0, "dropped": VideoRec.shared.json["dropped"] ?? 0, "on": VideoRec.shared.recording]
        j["midi"] = ["e16_in": E16Link.heardTotal, "e16_out": E16Link.sentTotal, "launchkey_in": Launchkey.heardTotal]
        j["main"] = ["busy_s": Heart.age, "hangs": Heart.hangs, "longest_s": Heart.longest]
        return j
    }

    func state() -> [String: Any] {
        var s = Api.shared.stateForDebug()
        let ui = UIState.shared
        s["build"] = Debug.build; s["uptime_s"] = Int(Date().timeIntervalSince(started)); s["pid"] = ProcessInfo.processInfo.processIdentifier
        s["port"] = Api.shared.port
        s["windows"] = NSApp.windows.filter { $0.isVisible || $0.isMiniaturized }.map { w -> [String: Any] in
            ["title": w.title, "frame": [w.frame.minX, w.frame.minY, w.frame.width, w.frame.height], "screen": w.screen?.localizedName ?? "",
             "minimized": w.isMiniaturized, "key": w.isKeyWindow, "main": w === Debug.mainWindow, "occluded": !w.occlusionState.contains(.visible)] }
        s["screens"] = NSScreen.screens.map { ["name": $0.localizedName, "frame": [$0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height]] as [String: Any] }
        s["app_active"] = NSApp.isActive; s["app_hidden"] = NSApp.isHidden
        s["ui"] = ["screen": Gang.shared.screen ? "gang" : "stage", "search": ui.search, "query": ui.query, "filter": ui.filter.rawValue,
                   "recorder_open": ui.recOpen, "layers_open": ui.layersOpen, "launchkey_face": Launchkey.shared.showFace,
                   "skin": SkinStore.shared.id.rawValue, "help_line": HelpLine.shared.line.map { "\($0.device) · \($0.name): \($0.what): \($0.value)" } ?? "",
                   "help_age_s": Date().timeIntervalSince(HelpLine.shared.at), "faded": ui.faded]
        s["transition"] = Transition.shared.route([:])
        s["gang"] = Gang.shared.json
        s["clean"] = CleanRender.shared.json
        s["library"] = Library.shared.json
        s["launchkey"] = Launchkey.shared.json
        s["e16"] = E16Link.shared.json
        s["virtual"] = ["e16": Virtual.shared.e16On, "launchkey": Virtual.shared.launchkeyOn]
        s["timing"] = timing()
        s["health"] = health()
        return s
    }

    /// on the main thread; `reply` may be called later (a shot waits for the next frame, the self test for its steps)
    func route(_ r: Api.Req, reply: @escaping (Reply) -> Void) {
        let b = r.body
        switch (r.method, r.path) {
        case ("GET", "/debug"), ("GET", "/debug/"):
            reply(Debug.json(["ok": true, "routes": Debug.routes, "rule": "MANTRA_MANIFEST modules/debug-layer.md"]))
        case ("GET", "/debug/state"): reply(Debug.json(state()))
        case ("GET", "/debug/timing"): reply(Debug.json(timing()))
        case ("GET", "/debug/actions"):
            reply(Debug.json(["ok": true, "actions": Act.all.map { ["name": $0.name, "args": $0.args, "control": $0.control] }]))
        case ("POST", "/debug/do"):
            guard let n = (b["action"] as? String) ?? (b["name"] as? String), Act.find(n) != nil else {
                reply(Debug.json(["ok": false, "error": "action? GET /debug/actions"], 400)); return }
            let res = Act.run(n, b, from: "door")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {       // the result as the window has it a moment later
                var j: [String: Any] = ["ok": !(res is String), "action": n]
                if let res { j["result"] = JSONSerialization.isValidJSONObject(["r": res]) ? res : "\(res)" as Any }
                if res is String { j["error"] = res }
                j["help_line"] = HelpLine.shared.line.map { "\($0.device) · \($0.name): \($0.what): \($0.value)" } ?? ""
                j["preset"] = VJ.shared.preset
                reply(Debug.json(j))
            }
        case ("GET", "/debug/shot"):
            let what = r.query["what"] ?? "window", raw = r.query["raw"] == "1"
            func give(_ rep: NSBitmapImageRep?, _ extra: [String: Any]) {
                guard let rep, let saved = Shot.save(rep, what, to: r.query["save"]) else {
                    reply(Debug.json(["ok": false, "what": what, "error": extra["error"] ?? "nothing drawn"], 500)); return }
                let (path, png) = saved
                vlog("shot", "\(what) \(rep.pixelsWide)x\(rep.pixelsHigh) -> \(path)")
                if raw { reply(Reply(code: 200, body: png, type: "image/png")); return }
                var j = Shot.measure(rep); j["ok"] = true; j["what"] = what; j["path"] = path
                for (k, v) in extra { j[k] = v }
                reply(Debug.json(j))
            }
            if what == "window" { Shot.window { give($0, $1) } }
            else if what.hasPrefix("float:") {                      // v20: a floating dock's own window
                let id = String(what.dropFirst(6))
                if let w = Dock.shared.floatWindow(id), let cv = w.contentView { cv.layoutSubtreeIfNeeded(); give(Shot.cache(cv), ["frame": [w.frame.minX, w.frame.minY, w.frame.width, w.frame.height]]) }
                else { reply(Debug.json(["ok": false, "error": "\(id) does not float"], 400)) }
            }
            else if what == "stage" {
                Shot.stage { img in give(img.flatMap { $0.tiffRepresentation }.flatMap { NSBitmapImageRep(data: $0) }, img == nil ? ["error": "the stage drew no frame"] : [:]) }
            } else if let p = Panels.all.first(where: { $0.id == what }) { Shot.panel(p) { give($0, [:]) } }
            else { reply(Debug.json(["ok": false, "error": "what = window | stage | " + Panels.all.map { $0.id }.joined(separator: " | ")], 400)) }
        case ("POST", "/debug/selftest"):
            SelfTest.run(only: (b["only"] as? [String]).map(Set.init)) { reply(Debug.json($0)) }
        case ("GET", "/debug/virtual"): var j = Virtual.shared.json; j["ok"] = true; reply(Debug.json(j))
        case ("POST", "/debug/virtual"):
            if let e = b["e16"] as? Bool { Virtual.shared.setE16(e) }
            if let l = b["launchkey"] as? Bool { Virtual.shared.setLaunchkey(l) }
            var j = Virtual.shared.json; j["ok"] = true; reply(Debug.json(j))
        case ("POST", "/debug/hang"):
            let s = max(0.1, min(10, Act.num(b["seconds"]) ?? 3))
            vlog("hang", "the main thread held \(s) s on purpose (POST /debug/hang)")
            reply(Debug.json(["ok": true, "holding_s": s]))
            DispatchQueue.main.async { Thread.sleep(forTimeInterval: s) }
        case ("POST", "/debug/mark"):
            vlog("mark", b["text"] as? String ?? ""); reply(Debug.json(["ok": true, "n": DebugLog.shared.count]))
        default: reply(Debug.json(["ok": false, "error": "unknown debug route; GET /debug lists them"], 404))
        }
    }
}

// MARK: - 6. the self test
enum SelfTest {
    struct Check { let name: String; let run: (@escaping (Bool, String) -> Void) -> Void }
    static func after(_ s: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f) }

    static var checks: [Check] { [
        Check(name: "main_thread") { done in done(Heart.age < 0.5, String(format: "heartbeat %.2f s ago", Heart.age)) },
        Check(name: "log_file") { done in
            let n = DebugLog.shared.count; vlog("selftest", "log check")
            SelfTest.after(0.3) { let ok = FileManager.default.isWritableFile(atPath: DebugLog.shared.path) && DebugLog.shared.count > n
                done(ok, DebugLog.shared.path) } },
        Check(name: "stage_running") { done in
            let s = Stage.shared
            done(s.ready && !s.names.isEmpty && s.fps > 15, String(format: "ready %@, %d visualizations, %.0f fps", s.ready ? "yes" : "no", s.names.count, s.fps)) },
        Check(name: "stage_shot") { done in
            Shot.stage { img in
                guard let img, let t = img.tiffRepresentation, let r = NSBitmapImageRep(data: t) else { done(false, "no frame"); return }
                let m = Shot.measure(r); done(!(m["blank"] as? Bool ?? true), "\(m["w"]!)x\(m["h"]!), lit \(m["lit"]!), colours \(m["colours"]!)") } },
        Check(name: "window_shot") { done in
            Shot.window { rep, x in
                guard let rep else { done(false, "\(x["error"] ?? "nothing")"); return }
                let m = Shot.measure(rep); done(!(m["blank"] as? Bool ?? true) && (x["stage_in"] as? Bool ?? false),
                                                "\(m["w"]!)x\(m["h"]!), lit \(m["lit"]!), stage in it \(x["stage_in"]!), minimized \(x["minimized"]!)") } },
        Check(name: "panel_shots") { done in
            var left = Panels.all, bad: [String] = [], good: [String] = []
            func next() {
                guard let p = left.first else { done(bad.isEmpty, "drawn: \(good.joined(separator: " ")); blank: \(bad.joined(separator: " "))"); return }
                left.removeFirst()
                Shot.panel(p) { rep in
                    if let rep, !(Shot.measure(rep)["blank"] as? Bool ?? true) { good.append(p.id) }
                    else if p.id == "help" && Date().timeIntervalSince(HelpLine.shared.at) >= 4 { good.append("help(empty: nothing touched in 4 s)") }   // v25: empty by design
                    else { bad.append(p.id) }
                    next() }
            }
            next() },
        Check(name: "e16_virtual_turn") { done in
            let vj = VJ.shared
            guard let p = vj.current?.knobs[0] else { done(false, "no knob 1"); return }
            let keep = (vj.offset[p.key], vj.on[p.key], vj.sw[p.key])
            let was = Virtual.shared.e16On
            Virtual.shared.setE16(true)
            let before = vj.offset[p.key] ?? 0, heard0 = E16Link.heardTotal
            Virtual.shared.e16([0xB0, 1, 3])
            SelfTest.after(0.35) {
                let moved = abs((vj.offset[p.key] ?? 0) - before) > 1e-9 || p.isSwitch
                let line = HelpLine.shared.line
                let ok = moved && E16Link.heardTotal > heard0 && (line?.device.hasPrefix("E16") ?? false)
                let say = "knob 1 \(p.label): offset \(before) -> \(vj.offset[p.key] ?? 0); heard \(E16Link.heardTotal - heard0); help '\(line?.device ?? "")'"
                SelfTest.restore(p, keep); if !was { Virtual.shared.setE16(false) }
                done(ok, say)
            } },
        Check(name: "e16_virtual_push16") { done in
            let was = Virtual.shared.e16On, open0 = UIState.shared.search
            Virtual.shared.setE16(true)
            if open0 { UIState.shared.close() }
            Virtual.shared.e16([0x90, 15, 127])
            SelfTest.after(0.35) {
                let ok = UIState.shared.search
                UIState.shared.close(); if open0 { UIState.shared.open() }
                if !was { Virtual.shared.setE16(false) }
                done(ok, "knob 16 push opened the search: \(ok)")
            } },
        Check(name: "launchkey_virtual") { done in
            let lk = Launchkey.shared, vj = VJ.shared
            guard let p = vj.current?.knobs[0] else { done(false, "no knob 1"); return }
            let keep = (vj.offset[p.key], vj.on[p.key], vj.sw[p.key])
            let was = Virtual.shared.launchkeyOn
            Virtual.shared.setLaunchkey(true)
            let h0 = Launchkey.heardTotal
            SelfTest.after(0.2) {
                Virtual.shared.launchkey("shift", value: 127)
                SelfTest.after(0.25) {
                    let shiftOn = lk.shift
                    Virtual.shared.launchkey("shift", value: 0)
                    Virtual.shared.launchkey("knob 1", value: 90)
                    SelfTest.after(0.35) {
                        let ok = shiftOn && !lk.shift && lk.lastControl.contains("knob 1") && Launchkey.heardTotal - h0 >= 3
                        let say = "shift seen \(shiftOn), knob 1 seen '\(lk.lastControl)', heard \(Launchkey.heardTotal - h0), help '\(HelpLine.shared.line?.device ?? "")'"
                        SelfTest.restore(p, keep); if !was { Virtual.shared.setLaunchkey(false) }
                        done(ok, say)
                    }
                }
            } },
        Check(name: "actions_panels") { done in
            let u = UIState.shared, lk = Launchkey.shared
            let r0 = u.recOpen, l0 = u.layersOpen, f0 = lk.showFace
            Act.run("rec.panel", ["on": true], from: "selftest"); Act.run("layers.panel", ["on": false], from: "selftest")
            Act.run("novation.face", ["on": !f0], from: "selftest")
            SelfTest.after(0.3) {
                let ok = u.recOpen && !u.layersOpen && lk.showFace == !f0
                u.recOpen = r0; u.layersOpen = l0; lk.showFace = f0
                done(ok, "rec panel opened, layers closed, Launchkey face flipped and all put back")
            } },
        Check(name: "transition_route") { done in
            let j = Transition.shared.route([:]); done(j["kind"] != nil, "kind \(j["kind"] ?? "?") len \(j["len"] ?? "?")") },
        Check(name: "frame_timing") { done in
            // v25: its own fresh 3 s after the other checks (their shots and panels slowed the window before); the bar is the
            // picture keeping up (>= 24 answered frames a second, p95 under 50 ms); ticks at 60 Hz that find a frame still
            // running are counted as skipped and are normal when the page draws ~30 a second
            SelfTest.after(3.0) {
                let t = Stage.shared.timingWindow(3.0)
                let p95 = t["tick_ms_p95"] as? Double ?? 999, n = t["answered"] as? Int ?? 0, fps = Double(n) / 3.0
                done(fps >= 24 && p95 < 50, String(format: "last 3 s: %.1f frames/s, tick p95 %.1f ms, max %.1f ms, minimized %@",
                                                   fps, p95, t["tick_ms_max"] as? Double ?? 0, "\(Debug.mainWindow?.isMiniaturized ?? false)")) } },
    ] }
    static func restore(_ p: Param, _ k: (Double?, Bool?, Double?)) {
        let vj = VJ.shared
        vj.offset[p.key] = k.0; vj.on[p.key] = k.1; vj.sw[p.key] = k.2; vj.live[p.key] = nil
        Stage.shared.override(p, Stage.currentOverride(p)); vj.touch(source: "selftest")
    }
    static func run(only: Set<String>?, done: @escaping ([String: Any]) -> Void) {
        var left = checks.filter { only == nil || only!.contains($0.name) }
        var results: [[String: Any]] = []
        let t0 = CACurrentMediaTime()
        vlog("selftest", "start (\(left.count) checks), window minimized: \(Debug.mainWindow?.isMiniaturized ?? false)")
        func next() {
            guard let c = left.first else {
                let failed = results.filter { !($0["ok"] as? Bool ?? false) }.count
                vlog("selftest", "done: \(results.count - failed) pass, \(failed) fail")
                done(["ok": failed == 0, "pass": results.count - failed, "fail": failed, "checks": results,
                      "seconds": CACurrentMediaTime() - t0, "minimized": Debug.mainWindow?.isMiniaturized ?? false,
                      "only_hands": "the real E16 / Launchkey lights and displays, the feel of the knobs, the sound on his speakers"])
                return
            }
            left.removeFirst()
            let s = CACurrentMediaTime()
            var answered = false
            c.run { ok, detail in
                if answered { return }; answered = true
                results.append(["name": c.name, "ok": ok, "detail": detail, "ms": Int((CACurrentMediaTime() - s) * 1000)])
                vlog("selftest", "\(ok ? "PASS" : "FAIL") \(c.name): \(detail)")
                DispatchQueue.main.async { next() }
            }
            SelfTest.after(8) { if !answered { answered = true; results.append(["name": c.name, "ok": false, "detail": "no answer in 8 s"]); next() } }
        }
        next()
    }
}
