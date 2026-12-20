// VideoRec.swift: the RECORDER (v8, 20.12.2026). Marko: "Please update my VJ app with the recorder. And in the recorder screen I can
// choose which layers of visualization I am recording, and also which resolution and which frame rate I am recording ... when I
// record, E16 or Novation keyboard are not recorded, only shown on the screen."
// The recorder screen (REC in the top bar): layers (visualization, custom pattern, image, text; each a switch, green on / white off),
// resolution (1920x1080 default, full HD rule; 1280x720), frame rate (25 default, 30, 50, 60), format (ProRes 422 .mov or H.264 .mp4),
// REC / STOP, time, frames written, frames dropped, the file. Files: ~/Movies/VJ Mantra/.
// How: web/rec.js draws the chosen layers only into an NV12 frame right after each render and sends it over a WebSocket to this
// file's listener (127.0.0.1, a free port); AVAssetWriter writes it at exactly frame n / fps. A frame the page could not give in
// time is written as the frame before (the time stays right) and counted as dropped. Measured on this Mac before building
// (VJ_MANTRA_PRIVATE tools/rec_page_test.py, the real stage page in a WKWebView): 1080p 25 fps, 0 dropped of 99.
// Nothing outside the page (E16, Novation, help line, hover marks, panels) can reach the file: it is SwiftUI, not in the page.
// The take (Recorder.swift: sound + knob moves for an exact offline render) can run beside it: the switch "Also keep the take".
// v15 GANG (Gang.swift): with the GANG screen open and GANG on, REC records on the SOURCE's frame clock: file frame k = source frame
// in + k, at the source's own rate, exactly in to out (a frame the page could not give = the one before again, counted and listed),
// time code = the source's at the in point, named "<source> take N", an event list (frame + what) and the source's sound beside it.
// The writer and the socket: FrameIO.swift (shared with the clean take). ProRes 4444 with alpha added; every file is a .mov (time code).
import Foundation
import AVFoundation
import CoreVideo
import CoreMedia
import Network
import SwiftUI
import AppKit
import WebKit
import QuartzCore

final class VideoRec: ObservableObject {
    static let shared = VideoRec()
    static let layerNames: [(String, String)] = [("visualization", "Visualization"), ("pattern", "Custom pattern"), ("image", "Image"), ("text", "Text")]
    static let sizes = ["1920x1080", "1280x720"]
    static let rates = [25, 30, 50, 60]
    static let formats: [(String, String)] = [("prores", "ProRes 422"), ("h264", "H.264"), ("prores4444", "ProRes 4444 + alpha")]

    // the choices, kept between starts
    @Published var layers: [String: Bool] { didSet { save() } }
    @Published var size: String { didSet { save() } }
    @Published var fps: Int { didSet { save(); Transition.shared.push() } }
    @Published var format: String { didSet { save() } }
    @Published var alsoTake: Bool { didSet { save() } }
    /// v15 ProRes 4444: black is see-through (alpha = the brightest channel), else the visualization is solid
    @Published var keyBlack: Bool { didSet { save() } }
    // the state
    @Published private(set) var recording = false
    @Published private(set) var finishing = false
    @Published private(set) var seconds: Double = 0
    @Published private(set) var written = 0
    @Published private(set) var dropped = 0             // = repeated frames (a frame the page could not give: the one before again)
    @Published private(set) var file = ""
    @Published private(set) var note = ""
    @Published private(set) var port: UInt16 = 0
    /// v15 GANG: this recording runs on the source's frame clock
    @Published private(set) var ganged = false
    @Published private(set) var gangFrames = 0          // frames the take will have (in to out)
    @Published private(set) var startTC = ""
    /// the last finished ganged take (its .events.json): what RENDER CLEAN TAKE renders
    @Published private(set) var lastTake = ""

    private let ud = UserDefaults.standard
    private init() {
        let l = ud.dictionary(forKey: "rec.layers") as? [String: Bool]
        layers = l ?? ["visualization": true, "pattern": true, "image": true, "text": true]
        size = ud.string(forKey: "rec.size").flatMap { VideoRec.sizes.contains($0) ? $0 : nil } ?? "1920x1080"
        let f = ud.integer(forKey: "rec.fps"); fps = VideoRec.rates.contains(f) ? f : 25
        let fm = ud.string(forKey: "rec.format") ?? "prores"
        format = VideoRec.formats.contains { $0.0 == fm } ? fm : "prores"
        alsoTake = ud.bool(forKey: "rec.take")
        keyBlack = ud.object(forKey: "rec.key") as? Bool ?? true
        lastTake = ud.string(forKey: "rec.lastTake") ?? ""
    }
    private func save() {
        ud.set(layers, forKey: "rec.layers"); ud.set(size, forKey: "rec.size"); ud.set(fps, forKey: "rec.fps")
        ud.set(format, forKey: "rec.format"); ud.set(alsoTake, forKey: "rec.take"); ud.set(keyBlack, forKey: "rec.key")
    }
    var folder: String { NSString(string: "~/Movies/VJ Mantra").expandingTildeInPath }
    var dims: (Int, Int) {
        let p = size.split(separator: "x").compactMap { Int($0) }
        return p.count == 2 ? (p[0] & ~3, p[1] & ~1) : (1920, 1080)
    }

    // MARK: the socket the page sends the frames to
    private let sock = FrameSocket(label: "vjmantra.rec.net")
    private let writeQ = DispatchQueue(label: "vjmantra.rec.write")
    private var fw: FrameWriter?                         // writeQ only
    func listen() {
        sock.onPort = { [weak self] p in DispatchQueue.main.async { self?.port = p } }
        sock.onFail = { [weak self] m in DispatchQueue.main.async { self?.note = m } }
        sock.onFrame = { [weak self] d in self?.writeQ.async { self?.fw?.write(d) } }
        sock.onClose = { [weak self] in DispatchQueue.main.async { self?.socketClosed() } }
        sock.listen()
    }

    // MARK: start / stop
    private var t0: CFTimeInterval = 0
    private var clockOn = false
    private var asked = -1
    private var tick: Timer?
    private var run = 0                     // which recording (a late close of an old one finishes nothing)
    private var dur = CMTime(value: 1, timescale: 25)
    // the ganged take
    private var gIn = 0, gTotal = 0, gPreroll = 0, gReachedEnd = false
    private var gEvents: [[String: Any]] = []
    private var gStart: [String: Any] = [:]
    private var gBase = ""                               // the file name without .mov

    /// Stage.tick: the frame of the file this tick should capture (-1: none)
    func due() -> Int {
        guard recording, clockOn, !finishing, !ganged else { return -1 }
        let ix = Int((CACurrentMediaTime() - t0) * Double(fps))
        if ix > asked { asked = ix; return ix }
        return -1
    }
    /// v14: the recording's frame position now (fractional), -1 when not recording: the page's transitions count frames by it
    func framePos() -> Double {
        guard recording, clockOn, !finishing, !ganged else { return -1 }
        return (CACurrentMediaTime() - t0) * Double(fps)
    }
    /// v15 GANG: source frame n is being drawn; the file's frame for it (n - in), or -1. Reaching the out point ends the take.
    func gangDue(_ n: Int) -> Int {
        guard recording, ganged, clockOn, !finishing else { return -1 }
        let ix = n - gIn
        if ix >= gTotal { gReachedEnd = true; DispatchQueue.main.async { self.stop() }; return -1 }
        if ix >= 0 && ix > asked { asked = ix; if ix == gTotal - 1 { gReachedEnd = true }; return ix }
        return -1
    }
    /// the source reached its end (or the out point) with the take running
    func gangEnded() { if recording && ganged && !finishing { gReachedEnd = true; stop() } }
    /// v15 GANG: the event list (frame + what) beside the clip. frame: the take's frame the change is drawn first in (nil = the next one)
    func event(_ ev: String, _ f: [String: Any], frame: Int? = nil) {
        guard recording, ganged, !finishing else { return }
        var e = f; e["ev"] = ev
        e["f"] = (frame ?? Gang.shared.nextFrame) - gIn
        gEvents.append(e)
    }

    @discardableResult
    func start() -> String? {
        guard !recording, !finishing else { return "already recording" }
        guard Stage.shared.ready else { return "the stage is not ready yet" }
        guard port != 0 else { listen(); return "the recorder socket is not ready yet: try again in a second" }
        guard layers.values.contains(true) else { return "no layer chosen: switch at least one on" }
        let g = Gang.shared
        let gang = g.armed
        if gang, !g.audioReady { return "the source's sound is still being read" }
        let (W, H) = dims
        do { try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true) } catch { return "cannot make \(folder)" }
        var tc: StartTimecode
        var path: String
        if gang {
            dur = g.frameDur
            gIn = g.inF; gTotal = max(1, g.outF - g.inF); gPreroll = min(g.inF, Int((2 * g.fps).rounded()))     // 2 s before the in point warm the picture (drawn, not written)
            tc = g.timecode(at: gIn)
            gBase = folder + "/" + VideoRec.nextTake(folder: folder, source: g.name)
            path = gBase + ".mov"
        } else {
            dur = CMTime(value: 1, timescale: CMTimeScale(fps))
            tc = StartTimecode.wallClock(fps: fps)
            let stamp = DateFormatter(); stamp.dateFormat = "yyyy-MM-dd HH-mm-ss"
            path = folder + "/VJ Mantra \(stamp.string(from: Date())) \(W)x\(H) \(fps)fps.mov"
        }
        var fail = ""
        var made: FrameWriter?
        let codec = format, total = gTotal
        writeQ.sync {
            made = FrameWriter(url: URL(fileURLWithPath: path), codec: codec, W: W, H: H, dur: dur, realtime: true, tc: tc, failure: &fail)
            if gang { made?.limit = total }
            fw = made
        }
        guard made != nil else { return fail.isEmpty ? "the file could not be made" : fail }
        run += 1
        let me = run
        file = path; note = "starting"; seconds = 0; written = 0; dropped = 0; startTC = tc.text
        ganged = gang; gangFrames = gang ? gTotal : 0; gReachedEnd = false; gEvents = []
        recording = true; finishing = false; clockOn = false; asked = -1
        if gang {
            // the state at frame 0 (the clean take starts from it): gain, the transition, the preset, every knob, the layers
            gStart = ["source": g.url?.path ?? "", "in": gIn, "preroll": gPreroll]
            let f0 = gIn - gPreroll                                      // the state holds from the first pre-roll frame
            event("gain", ["v": Audio.shared.gain], frame: f0)
            event("transition", Transition.shared.opts, frame: f0)
            event("preset", ["name": VJ.shared.preset, "blend": 0], frame: f0)
            for p in VJ.shared.hooked { let o: Any = Stage.currentOverride(p).map { $0 as Any } ?? NSNull(); event("ov", ["key": p.key, "v": o], frame: f0) }
            for k in Layers.kinds { event("layer", ["layer": k, "state": Layers.shared[k].json, "event": "start"], frame: f0) }
        }
        let chosen = layers
        if !gang { Stage.shared.setTickRate(fps <= 30 ? fps * 2 : fps) }   // 25 -> 50 ticks a second (every second one is a frame)
        let o: [String: Any] = ["port": Int(port), "w": W, "h": H, "layers": chosen, "alpha": codec == "prores4444", "key": keyBlack]
        Stage.shared.callAsync("return await VJRec.start(o)", ["o": o]) { [weak self] r in
            guard let self, self.run == me, self.recording else { return }
            let j = Stage.obj(r as? String)
            if (j?["ok"] as? Bool) == true {
                self.t0 = CACurrentMediaTime(); self.clockOn = true; self.note = ""
                if gang { Gang.shared.rollForTake(from: self.gIn - self.gPreroll) }
                else if self.alsoTake, !Recorder.shared.recording { if let e = Recorder.shared.start() { self.note = "take: " + e } }
            } else {
                self.note = (j?["error"] as? String) ?? "the stage did not start recording"
                self.abort()
            }
        }
        tick?.invalidate()
        tick = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.refresh() }
        return nil
    }
    private func refresh() {
        if clockOn && !finishing { seconds = ganged ? Double(max(0, asked + 1)) * dur.seconds : CACurrentMediaTime() - t0 }
        writeQ.async { [weak self] in
            guard let self, let w = self.fw else { return }
            let wr = w.written, d = w.repeats.count, e = w.error
            DispatchQueue.main.async { self.written = wr; self.dropped = d; if !e.isEmpty { self.note = e } }
        }
    }
    private func abort() {
        Stage.shared.run("VJRec.stop()")
        Stage.shared.setTickRate(60)
        writeQ.sync { fw?.cancel(); fw = nil }
        tick?.invalidate(); tick = nil
        recording = false; finishing = false; clockOn = false; ganged = false
    }

    func stop() {
        guard recording, !finishing else { return }
        finishing = true; clockOn = false
        if !ganged { seconds = CACurrentMediaTime() - t0 }
        if Recorder.shared.recording { _ = Recorder.shared.stop() }
        if ganged { Gang.shared.pause() }
        Stage.shared.run("VJRec.stop()")                                // the page closes the socket after what it has buffered
        if !ganged { Stage.shared.setTickRate(60) }
        let me = run
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in if self?.run == me { self?.finish() } }
    }
    private func socketClosed() { if finishing { finish() } }
    private func finish() {
        guard recording, finishing else { return }
        recording = false
        let me = run, gang = ganged
        // a ganged take is exactly in to out (or in to where STOP was pressed): a frame that never came is the one before again
        let total = gang ? (gReachedEnd ? gTotal : max(1, asked + 1)) : 0
        let base = gBase, events = gEvents, startInfo = gStart
        writeQ.async { [weak self] in
            guard let self, let w = self.fw else { return }
            if gang { w.pad(to: total) }
            let wr = w.written, reps = w.repeats
            w.finish { ok, e in
                DispatchQueue.main.async {
                    self.fw = nil
                    guard self.run == me else { return }
                    self.written = wr; self.dropped = reps.count
                    self.note = ok ? "saved" : "the file did not close: " + e
                    if ok && gang {
                        let err = Gang.shared.writeTake(base: base, frames: total, repeats: reps, events: events, start: startInfo,
                                                        size: self.size, codec: self.format, key: self.keyBlack)
                        if let err { self.note = "saved; the event list: " + err }
                        else { self.lastTake = base + ".events.json"; self.ud.set(self.lastTake, forKey: "rec.lastTake")
                               self.note = "saved: \(total) frames (\(reps.count) repeated)" }
                        self.gangFrames = total
                    }
                    self.finishing = false
                    self.tick?.invalidate(); self.tick = nil
                }
            }
        }
    }
    func toggle() -> String? { if recording { stop(); return nil } else { return start() } }

    /// "<source> take N": the next free N in the folder
    static func nextTake(folder: String, source: String) -> String {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        let pre = source + " take "
        var n = 0
        for f in items where f.hasPrefix(pre) {
            let rest = f.dropFirst(pre.count)
            if let k = Int(rest.prefix { $0.isNumber }) { n = max(n, k) }
        }
        return pre + String(n + 1)
    }

    var json: [String: Any] {
        ["on": recording, "finishing": finishing, "seconds": seconds, "written": written, "dropped": dropped, "repeated": dropped, "file": file, "note": note,
         "layers": layers, "size": size, "fps": fps, "format": format, "key_black": keyBlack, "also_take": alsoTake, "folder": folder,
         "ganged": ganged, "gang_frames": gangFrames, "start_tc": startTC, "last_take": lastTake, "take": Recorder.shared.json]
    }
    /// POST /record {on?, layers?: {visualization, pattern, image, text}, size?, fps?, format?: prores|h264|prores4444, key?: bool, take?: bool}
    func route(_ b: [String: Any]) -> [String: Any] {
        if !recording && !finishing {
            if let l = b["layers"] as? [String: Any] { var x = layers; for (k, v) in l where x[k] != nil { x[k] = (v as? Bool) ?? x[k] }; layers = x }
            if let s = b["size"] as? String, VideoRec.sizes.contains(s) { size = s }
            if let f = (b["fps"] as? NSNumber)?.intValue, VideoRec.rates.contains(f) { fps = f }
            if let f = b["format"] as? String, VideoRec.formats.contains(where: { $0.0 == f }) { format = f }
            if let k = b["key"] as? Bool { keyBlack = k }
            if let t = b["take"] as? Bool { alsoTake = t }
        }
        let want = (b["on"] as? Bool) ?? !recording
        var e: String?
        if want && !recording { e = start() } else if !want && recording { stop() }
        var j = json; j["ok"] = e == nil; if let e { j["error"] = e }
        return j
    }
}

// MARK: the recorder screen
private let onGreen = Color(red: 0x33 / 255.0, green: 0xD1 / 255.0, blue: 0x7A / 255.0)

struct RecButton: View {
    @ObservedObject var rec = VideoRec.shared
    @ObservedObject var ui = UIState.shared
    var body: some View {
        Button { Act.run("rec.panel") } label: {
            Text(rec.recording ? String(format: "REC %d:%02d", Int(rec.seconds) / 60, Int(rec.seconds) % 60) : "REC")
                .font(.system(size: 12, weight: .heavy).monospacedDigit()).frame(width: 74, height: 22)
                .background(rec.recording ? onGreen : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(rec.recording ? Color.clear : Color.white, lineWidth: 1))
                .foregroundStyle(rec.recording ? Color.black : Color.white)
        }
        .buttonStyle(.plain)
        .help("The recorder: choose the layers, the resolution and the frame rate, then REC. Only the picture is recorded, never the controls.")
        .popover(isPresented: $ui.recOpen, arrowEdge: .bottom) { RecorderPanel().frame(width: 420) }
    }
}

/// a choice pill: green when on, white when off
private struct Pill: View {
    let title: String
    let on: Bool
    var enabled = true
    let act: () -> Void
    var body: some View {
        Button(action: act) {
            Text(title).font(.system(size: 12, weight: .semibold)).padding(.horizontal, 10).frame(height: 24)
                .background(on ? onGreen : Color.white, in: RoundedRectangle(cornerRadius: 5))
                .foregroundStyle(Color.black)
        }
        .buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.5)
    }
}

struct RecorderPanel: View {
    @ObservedObject var rec = VideoRec.shared
    @State private var err = ""
    var body: some View {
        let idle = !rec.recording && !rec.finishing
        VStack(alignment: .leading, spacing: 12) {
            Text("RECORDER").font(.system(size: 14, weight: .heavy)).tracking(1).foregroundStyle(.white)
            row("Layers") {
                HStack(spacing: 6) {
                    ForEach(VideoRec.layerNames, id: \.0) { item in
                        Pill(title: item.1, on: rec.layers[item.0] ?? false, enabled: idle) { rec.layers[item.0] = !(rec.layers[item.0] ?? false) }
                    }
                }
            }
            row("Resolution") {
                HStack(spacing: 6) { ForEach(VideoRec.sizes, id: \.self) { s in Pill(title: s, on: rec.size == s, enabled: idle) { rec.size = s } } }
            }
            row("Frame rate") {
                HStack(spacing: 6) { ForEach(VideoRec.rates, id: \.self) { f in Pill(title: "\(f)", on: rec.fps == f, enabled: idle) { rec.fps = f } } }
            }
            row("Format") {
                HStack(spacing: 6) { ForEach(VideoRec.formats, id: \.0) { item in Pill(title: item.1, on: rec.format == item.0, enabled: idle) { rec.format = item.0 } } }
            }
            if rec.format == "prores4444" {
                row("Alpha") {
                    Pill(title: rec.keyBlack ? "Black is see-through" : "Solid visualization", on: rec.keyBlack, enabled: idle) { rec.keyBlack.toggle() }
                }
            }
            row("Take") {
                Pill(title: "Also keep the take (sound + knob moves)", on: rec.alsoTake, enabled: idle) { rec.alsoTake.toggle() }
            }
            if Gang.shared.armed {
                Text("GANG is on: REC records on the source's frame clock, from IN to OUT, at the source's frame rate.")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(onGreen)
            }
            HStack(spacing: 12) {
                Button {
                    err = Act.run("rec.toggle") as? String ?? ""
                } label: {
                    Text(rec.recording ? (rec.finishing ? "SAVING" : "STOP") : "REC")
                        .font(.system(size: 15, weight: .heavy)).frame(width: 96, height: 34)
                        .background(rec.recording ? onGreen : Color.white, in: RoundedRectangle(cornerRadius: 6))
                        .foregroundStyle(Color.black)
                }
                .buttonStyle(.plain).disabled(rec.finishing)
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(format: "%d:%02d", Int(rec.seconds) / 60, Int(rec.seconds) % 60))
                        .font(.system(size: 18, weight: .bold).monospacedDigit()).foregroundStyle(.white)
                    Text("frames \(rec.written)   repeated \(rec.dropped)")
                        .font(.system(size: 11).monospacedDigit()).foregroundStyle(rec.dropped > 0 ? Color.orange : Color.white.opacity(0.7))
                }
            }
            if !rec.file.isEmpty {
                HStack {
                    Text(rec.file.replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(.system(size: 11)).foregroundStyle(.white.opacity(0.8))
                        .lineLimit(2).textSelection(.enabled)
                    Spacer()
                    Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: rec.file)]) }
                        .disabled(rec.recording)
                }
            }
            let msg = err.isEmpty ? rec.note : err
            if !msg.isEmpty { Text(msg).font(.system(size: 11)).foregroundStyle(msg == "saved" ? onGreen : Color.orange) }
            Text("Only the chosen layers go into the file: the E16, the keyboard, the help line and every control are never recorded. A layer fed into the visualization is part of it; switched off here, it is not fed while recording.")
                .font(.system(size: 10)).foregroundStyle(.white.opacity(0.55)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(Color(red: 0.07, green: 0.07, blue: 0.08).opacity(0.96))
        .preferredColorScheme(.dark)
    }
    private func row<C: View>(_ t: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(t.uppercased()).font(.system(size: 10, weight: .bold)).tracking(0.8).foregroundStyle(.white.opacity(0.6))
            c()
        }
    }
}
