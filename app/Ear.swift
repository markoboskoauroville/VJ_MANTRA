// Ear.swift: the app's side of the ear (v17). The same sound the visuals listen to (Audio.take) goes into a mono ring of 16384;
// twenty times a second PitchChord.swift says what plays: note, chord, bass, key. When MY PLAYING FEEDS THE VISUALS is on, the
// instrument's sound is added to the same ring (Instrument.swift), so the ear hears him too ("mine" in the answer says so).
// GET /pitch, POST /pitch {a_ref, on}, POST /pitch/analyze {path} (a file through the same code, for the proof table).
import Foundation
import AVFoundation

final class Ear: ObservableObject {
    static let shared = Ear()
    @Published private(set) var now = PitchNow()
    @Published private(set) var mine = false            // his instrument sound is in what the ear heard
    @Published var on: Bool = UserDefaults.standard.object(forKey: "ear.on") as? Bool ?? true { didSet { UserDefaults.standard.set(on, forKey: "ear.on") } }
    @Published var aRef: Double = UserDefaults.standard.object(forKey: "ear.aref") as? Double ?? 440 {
        didSet { UserDefaults.standard.set(aRef, forKey: "ear.aref"); q.async { self.pc?.aRef = self.aRef } }
    }
    /// v19: STEADY (true, default) / FAST chord names (PitchChord.steady)
    @Published var steady: Bool = UserDefaults.standard.object(forKey: "ear.steady") as? Bool ?? true {
        didSet { UserDefaults.standard.set(steady, forKey: "ear.steady"); q.async { self.pc?.steady = self.steady } }
    }
    private let cap = 16384
    private var ring = [Float](repeating: 0, count: 16384)
    private var w = 0
    private var lock = os_unfair_lock()
    private var rate: Double = 48000
    private var pc: PitchChord?
    private var mineAt = Date.distantPast
    private let q = DispatchQueue(label: "vj.ear", qos: .utility)
    private var timer: DispatchSourceTimer?

    func start() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 0.5, repeating: 0.05)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume(); timer = t
    }
    /// the input's thread (Audio.take): stereo in, mono kept
    func feed(_ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>, _ n: Int, rate: Double) {
        os_unfair_lock_lock(&lock)
        if rate != self.rate { self.rate = rate }
        for i in 0..<n { ring[w] = (l[i] + r[i]) * 0.5; w = (w + 1) % cap }
        os_unfair_lock_unlock(&lock)
    }
    /// his instrument (Instrument.swift, when MY PLAYING FEEDS THE VISUALS is on): its own ring, already at the input's rate
    /// (Audio.mixMine resamples), added to the input's newest samples at each analysis
    private var mineRing = [Float](repeating: 0, count: 16384)
    private var mw = 0
    func feedMine(_ x: [Float]) {
        os_unfair_lock_lock(&lock)
        var p: Float = 0
        for v in x { mineRing[mw] = v; mw = (mw + 1) % cap; p = max(p, abs(v)) }
        os_unfair_lock_unlock(&lock)
        if p > 0.01 { mineAt = Date() }
    }
    private func tick() {
        guard on else { return }
        os_unfair_lock_lock(&lock)
        let r = rate
        var x = [Float](repeating: 0, count: 8192)
        for i in 0..<8192 { x[i] = ring[(w - 8192 + i + cap) % cap] }
        let fresh = Date().timeIntervalSince(mineAt) < 0.5
        if fresh { for i in 0..<8192 { x[i] += mineRing[(mw - 8192 + i + cap) % cap] } }
        os_unfair_lock_unlock(&lock)
        if pc == nil || pc!.rate != r { pc = PitchChord(rate: r); pc!.aRef = aRef; pc!.steady = steady }
        let n = pc!.analyse(x)
        let m = fresh
        DispatchQueue.main.async {
            if n.chord != self.now.chord || n.key != self.now.key || abs(n.confidence - self.now.confidence) > 0.05 || n.cents != self.now.cents || m != self.mine {
                self.now = n; self.mine = m
            }
        }
    }

    var json: [String: Any] { var j = now.json; j["mine"] = mine; j["on"] = on; j["a_ref"] = aRef; j["steady"] = steady; return j }
    func route(_ b: [String: Any]) -> [String: Any] {
        if let v = b["on"] as? Bool { on = v }
        if let v = b["a_ref"] as? Double, (400...480).contains(v) { aRef = v }
        if let v = b["steady"] as? Bool { steady = v }
        var j = json; j["ok"] = true; return j
    }

    /// a file through the same code as live: every 50 ms an analysis of the 8192 samples before it (smoothing and hysteresis on),
    /// the answers as a timeline, and the answer most often shown in the second half (the steady one)
    static func analyse(path: String, seconds: Double = 60, every: Double = 0.05, aRef: Double = 440, steady: Bool = true) -> [String: Any] {
        guard let f = try? AVAudioFile(forReading: URL(fileURLWithPath: path)) else { return ["ok": false, "error": "cannot open \(path)"] }
        let fmt = f.processingFormat
        let frames = AVAudioFrameCount(min(Double(f.length), seconds * fmt.sampleRate))
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames), (try? f.read(into: buf, frameCount: frames)) != nil,
              let ch = buf.floatChannelData else { return ["ok": false, "error": "cannot read \(path)"] }
        let n = Int(buf.frameLength), chans = Int(fmt.channelCount)
        var mono = [Float](repeating: 0, count: n)
        for c in 0..<chans { for i in 0..<n { mono[i] += ch[c][i] / Float(chans) } }
        let pc = PitchChord(rate: fmt.sampleRate)
        pc.aRef = aRef; pc.perSecond = 1 / every; pc.steady = steady
        let step = Int(every * fmt.sampleRate)
        var line: [[String: Any]] = []
        var count: [String: Int] = [:]
        var last = PitchNow()
        var cents: [Int] = []
        var pos = 8192
        while pos <= n {
            let now = pc.analyse(Array(mono[(pos - 8192)..<pos]))
            let t = Double(pos) / fmt.sampleRate
            line.append(["t": (t * 100).rounded() / 100, "chord": now.chord, "note": now.note, "cents": now.cents, "confidence": (now.confidence * 100).rounded() / 100, "key": now.key])
            if pos > n / 2 { count[now.chord, default: 0] += 1; if now.midi >= 0 { cents.append(now.cents) } }
            last = now
            pos += step
        }
        let changes = zip(line.dropFirst(), line).filter { ($0.0["chord"] as? String) != ($0.1["chord"] as? String) }.count
        let top = count.max { $0.value < $1.value }?.key ?? ""
        return ["ok": true, "path": path, "rate": fmt.sampleRate, "seconds": Double(n) / fmt.sampleRate, "steady": top, "mode": steady ? "steady" : "fast", "changes": changes,
                "steady_share": count.isEmpty ? 0 : Double(count[top] ?? 0) / Double(count.values.reduce(0, +)),
                "cents_median": cents.isEmpty ? 0 : cents.sorted()[cents.count / 2], "last": last.json, "timeline": line]
    }
}
