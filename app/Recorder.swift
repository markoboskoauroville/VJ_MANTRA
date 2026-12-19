// Recorder.swift: VJ4 recording (19.12.2026). Live, the stage is only the web view (never a readback); a TAKE is written instead:
//   take.wav   the sound in, int16 stereo, 44-byte header (the sound clock: t seconds = samples / rate)
//   take.json  {format, fps 25, rate, wav, gain, params (the hooked knobs), preset0, events: [{t, ev, ...}]}
// events: ov {key, v|null} (a knob's offset or a switch), preset {name, blend}, gain {v}, layer {layer, state, event} (LAYERS: logged,
// not drawn offline yet). The 1080p / 4K file is rendered OFFLINE from this at exactly 1/25 s a frame: VJ_MANTRA_PRIVATE
// tools/take_render.py + web/take_render.html (same hook.js as the stage). Folder: /Volumes/EXT_1TB/VJ_MANTRA/takes/<stamp>
// (the Mac's ~/Movies/VJ Mantra/takes when the disk is not there). API: POST /record {on: true|false, name?}, GET /state "recording".
import Foundation
import SwiftUI
import os

final class Recorder: ObservableObject {
    static let shared = Recorder()
    @Published private(set) var recording = false
    @Published private(set) var seconds: Double = 0
    @Published private(set) var folder = ""
    @Published private(set) var note = ""

    private var lock = os_unfair_lock()
    private var samples: Int64 = 0                    // written to take.wav (the sound clock)
    private var rate: Double = 48000
    private var wav: FileHandle?
    private var events: [[String: Any]] = []
    private var on = false
    private var tick: Timer?
    private var startedAt = Date()

    /// the sound clock now, seconds (0 when not recording)
    var now: Double {
        os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }
        return on ? Double(samples) / rate : 0
    }

    // MARK: start / stop
    @discardableResult
    func start(name: String? = nil) -> String? {
        guard !recording else { return "already recording" }
        guard !Audio.shared.source.isEmpty else { return "no sound in: the take's clock is the sound; choose an input first" }
        let stamp = DateFormatter(); stamp.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let ext = "/Volumes/EXT_1TB"
        let root = FileManager.default.fileExists(atPath: ext) ? ext + "/VJ_MANTRA/takes"
            : NSString(string: "~/Movies/VJ Mantra/takes").expandingTildeInPath
        let label = (name ?? "").isEmpty ? "" : "_" + (name ?? "").replacingOccurrences(of: "/", with: "-")
        let dir = root + "/" + stamp.string(from: Date()) + label
        do { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) } catch { return "cannot make \(dir)" }
        guard FileManager.default.createFile(atPath: dir + "/take.wav", contents: nil), let h = FileHandle(forWritingAtPath: dir + "/take.wav") else { return "cannot write take.wav" }
        h.write(Recorder.header(rate: Audio.shared.rate, frames: 0))
        os_unfair_lock_lock(&lock)
        wav = h; samples = 0; rate = Audio.shared.rate; events = []; on = true
        os_unfair_lock_unlock(&lock)
        folder = dir; note = ""; startedAt = Date(); recording = true; seconds = 0
        // the state at t = 0: the preset, every hooked knob as it stands, the gain, the layers
        log("gain", ["v": Audio.shared.gain])
        log("preset", ["name": VJ.shared.preset, "blend": 0])
        for p in VJ.shared.hooked { let o: Any = Stage.currentOverride(p).map { $0 as Any } ?? NSNull(); log("ov", ["key": p.key, "v": o]) }
        for k in Layers.kinds { log("layer", ["layer": k, "state": Layers.shared[k].json, "event": "start"]) }
        tick = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.seconds = self.now
            if self.seconds < 0.001 && Date().timeIntervalSince(self.startedAt) > 1.5 { self.note = "no sound arriving: the clock is not running" }
        }
        return nil
    }

    func stop() -> [String: Any] {
        guard recording else { return ["ok": false, "error": "not recording"] }
        tick?.invalidate(); tick = nil
        os_unfair_lock_lock(&lock)
        on = false
        let n = samples, h = wav, ev = events, r = rate
        wav = nil
        os_unfair_lock_unlock(&lock)
        if let h { h.seek(toFileOffset: 0); h.write(Recorder.header(rate: r, frames: n)); try? h.close() }
        let ps = VJ.shared.hooked.map { ["key": $0.key, "var": $0.v, "kind": $0.kind, "lo": $0.lo, "hi": $0.hi] as [String: Any] }
        let take: [String: Any] = ["format": "vjmantra-take-1", "app": APP_NAME, "version": VERSION, "fps": 25, "rate": r, "wav": "take.wav",
                                   "gain": ev.first { $0["ev"] as? String == "gain" }?["v"] ?? 1, "seconds": Double(n) / r, "frames_25": Int(Double(n) / r * 25),
                                   "params": ps, "events": ev]
        if let d = try? JSONSerialization.data(withJSONObject: take, options: [.sortedKeys, .prettyPrinted]) { try? d.write(to: URL(fileURLWithPath: folder + "/take.json")) }
        recording = false
        return ["ok": true, "folder": folder, "seconds": Double(n) / r, "events": ev.count, "render": "python3 ~/Developer/VJ_MANTRA_PRIVATE/tools/take_render.py film \(folder) OUT --size 3840x2160"]
    }

    // MARK: from the input's thread and from the changes
    /// Audio.take(): the raw input, before the gain
    func feed(_ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>, _ n: Int) {
        os_unfair_lock_lock(&lock)
        guard on, let h = wav else { os_unfair_lock_unlock(&lock); return }
        var d = Data(count: n * 4)
        d.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: Int16.self)
            for i in 0..<n { p[2 * i] = Int16(max(-1, min(1, l[i])) * 32767); p[2 * i + 1] = Int16(max(-1, min(1, r[i])) * 32767) }
        }
        h.write(d)
        samples += Int64(n)
        os_unfair_lock_unlock(&lock)
    }
    /// an event at the sound clock (at: a clock read earlier, for a change that finished a moment after it was asked)
    func log(_ ev: String, _ f: [String: Any], at: Double? = nil) {
        guard recording else { return }
        var e = f; e["ev"] = ev; e["t"] = at ?? now
        os_unfair_lock_lock(&lock); events.append(e); os_unfair_lock_unlock(&lock)
    }

    static func header(rate: Double, frames: Int64) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        let bytes = UInt32(truncatingIfNeeded: frames * 4)
        d.append(Data("RIFF".utf8)); u32(36 &+ bytes); d.append(Data("WAVEfmt ".utf8)); u32(16); u16(1); u16(2)
        u32(UInt32(rate)); u32(UInt32(rate) * 4); u16(4); u16(16); d.append(Data("data".utf8)); u32(bytes)
        return d
    }
    var json: [String: Any] {
        ["on": recording, "seconds": seconds, "folder": folder, "note": note]
    }
}

struct RecButton: View {
    @ObservedObject var rec = Recorder.shared
    var body: some View {
        Button {
            if rec.recording { _ = rec.stop() } else { _ = rec.start() }
        } label: {
            Text(rec.recording ? String(format: "REC %d:%02d", Int(rec.seconds) / 60, Int(rec.seconds) % 60) : "REC")
                .font(.system(size: 12, weight: .heavy).monospacedDigit()).frame(width: 74, height: 22)
                .background(rec.recording ? Color(red: 0.2, green: 0.82, blue: 0.48) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(rec.recording ? Color.clear : Color.white, lineWidth: 1))
                .foregroundStyle(rec.recording ? Color.black : Color.white)
        }
        .buttonStyle(.plain)
        .help("Record a take: the knob moves and the sound, written to a folder; the 1080p / 4K file is rendered from it afterwards at exactly 25 fps")
    }
}
