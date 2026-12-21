// Stage.swift: the picture (VJ2, 19.12.2026). The engine decision (VJ_MANTRA_PRIVATE ENGINE.md, the strategy tab, 19.12.2026):
// butterchurn in a WKWebView, the Meditation Room pattern (MANTRA_ROOM/mac/app/Viz.swift, copied and changed). LIVE = the web
// view itself, full screen on the second display (the projector), never a readback.
// Swift drives it 60 times a second with the last 1024 samples of the sound in (Audio.swift); the page renders one frame and
// answers with the values the preset ended that frame with (after the knobs): those reach the E16 and the screen (Params.swift).
// Driven from Swift, not requestAnimationFrame, so it keeps running behind other windows (occlusion detection switched off).
import AppKit
import WebKit
import QuartzCore
import SwiftUI

final class Stage: NSObject, ObservableObject, WKNavigationDelegate {
    static let shared = Stage()
    let web: WKWebView
    @Published var ready = false
    @Published var fps: Double = 0
    /// LIVE: the stage is full screen on another display
    @Published private(set) var live = false
    private var liveWindow: NSWindow?
    /// where the stage sits in the main window (the web view comes back here when LIVE ends)
    weak var home: NSView?
    private var timer: Timer?
    private var inflight = false
    private var cnt = 0, cntAt = Date(), n = 0

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 720), configuration: cfg)
        super.init()
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        let sel = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        if web.responds(to: sel) {
            typealias F = @convention(c) (AnyObject, Selector, Bool) -> Void
            unsafeBitCast(web.method(for: sel), to: F.self)(web, sel, false)
        }
        if let dir = Bundle.main.resourceURL?.appendingPathComponent("web") {
            web.loadFileURL(dir.appendingPathComponent("index.html"), allowingReadAccessTo: dir)
        }
    }

    func webView(_ w: WKWebView, didFinish _: WKNavigation!) {
        let vj = VJ.shared
        let ps = vj.hooked.map { ["key": $0.key, "var": $0.v, "kind": $0.kind, "lo": $0.lo, "hi": $0.hi] as [String: Any] }
        let pj = String(data: (try? JSONSerialization.data(withJSONObject: ps)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
        let saved = UserDefaults.standard.string(forKey: "preset") ?? ""
        let start = saved.isEmpty ? "0" : Stage.quote(saved)
        js("vj.init(\(pj), \(start))") { [weak self] s in
            guard let self, let j = Stage.obj(s) else { return }
            if let names = j["names"] as? [[Any]] { self.unresolved = names.filter { $0.count > 1 && $0[1] is NSNull }.compactMap { $0.first as? String } }
            if let p = j["preset"] as? [String: Any] { self.readPreset(p) }
            self.ready = true
            self.js("vj.names()") { n in self.names = (try? JSONSerialization.jsonObject(with: Data(n.utf8))) as? [String] ?? [] }
            for p in vj.hooked { self.override(p, Stage.currentOverride(p)) }   // the knobs as they stand
            Transition.shared.push()                                       // v14: the chosen transition
            self.start()
        }
    }
    /// knobs whose parameter the engine has no name for (GET /state shows them; VJ3 fixes the table)
    private(set) var unresolved: [String] = []
    /// every preset name (GET /presets), in the stage's order
    private(set) var names: [String] = []

    private var tickHz: Double = 60
    /// v8 RECORDER: the tick follows the recording's frame rate while recording (25 -> 50, 30 -> 60, 50, 60), 60 otherwise
    func setTickRate(_ hz: Int) {
        let h = Double(max(10, min(120, hz)))
        if h == tickHz { return }
        tickHz = h
        if timer != nil { start() }
    }
    private func start() {
        timer?.invalidate()
        let t = Timer(timeInterval: 1.0 / tickHz, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    // v16 DEBUG LAYER: frame timings (GET /debug/timing) and the stage's picture for /debug/shot
    private var tickMs: [Double] = []
    private var tickLog: [(t: Double, ms: Double)] = []      // v25: each answered tick with its time, for a fresh window (timingWindow)
    private var skippedAt: [Double] = []
    private(set) var ticks = 0, skipped = 0
    private var shotWaiters: [(NSImage?) -> Void] = []
    /// the next frame the page draws, copied right after it is drawn (the canvas keeps no picture after the task)
    func requestShot(_ done: @escaping (NSImage?) -> Void) {
        shotWaiters.append(done)
        if shotWaiters.count == 1 { run("vj.shotNext = 'image/png'") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in      // no frame in 2 s: answer without one
            guard let self, !self.shotWaiters.isEmpty else { return }
            let w = self.shotWaiters; self.shotWaiters = []; w.forEach { $0(nil) }
        }
    }
    private func gotShot(_ url: String) {
        guard let i = url.range(of: "base64,"), let d = Data(base64Encoded: String(url[i.upperBound...])) else { return }
        let img = NSImage(data: d)
        let w = shotWaiters; shotWaiters = []; w.forEach { $0(img) }
    }
    var timing: [String: Any] {
        timingWindow(nil)
    }
    /// v25: the stats of the ticks answered in the last `last` seconds only (nil = the last 300 ticks); not named timing(...): Any-typed literals then pick the method (the "(Function)" of v16)
    func timingWindow(_ last: Double?) -> [String: Any] {
        let now = CACurrentMediaTime()
        let s = (last.map { w in tickLog.filter { now - $0.t < w }.map { $0.ms } } ?? tickMs).sorted()
        let p95 = s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * 0.95))]
        return ["fps": fps, "tick_hz": tickHz, "ticks": ticks, "skipped": skipped, "skipped_10s": skippedAt.filter { now - $0 < 10 }.count,
                "tick_ms_mean": s.isEmpty ? 0 : s.reduce(0, +) / Double(s.count), "tick_ms_p95": p95, "tick_ms_max": s.isEmpty ? 0.0 : s[s.count - 1], "window_s": last ?? 0, "answered": s.count,
                "note": "tick = Swift asks the page for one frame until the page answers (render + readback); skipped = a tick that found the last frame still running"]
    }
    private func tick() {
        guard ready else { return }
        if inflight {
            skipped += 1; let now = CACurrentMediaTime(); skippedAt.append(now)
            if skippedAt.count > 600 { skippedAt.removeFirst(skippedAt.count - 600) }
            return
        }
        inflight = true
        ticks += 1
        let t0 = CACurrentMediaTime()
        n += 1
        var l = "", r = "", cap = -1, rf = -1.0, el = -1.0
        if let g = Gang.shared.stageTick() {                             // v15 GANG: one drawing per source frame, the source's sound
            if g.skip { inflight = false; return }
            (l, r, cap, rf, el) = (g.l, g.r, g.cap, g.rf, g.el)
        } else {
            (l, r) = Audio.shared.scopeHex()
            cap = VideoRec.shared.due()                                  // v8: the frame of the file this tick captures (-1 none)
            rf = VideoRec.shared.framePos()                              // v14: the recording's frame clock (transitions exact in frames)
        }
        web.evaluateJavaScript("vj.tick('\(l)','\(r)',\(cap),\(rf),\(el))") { [weak self] res, _ in
            guard let s = self else { return }
            s.inflight = false
            s.tickMs.append((CACurrentMediaTime() - t0) * 1000); if s.tickMs.count > 300 { s.tickMs.removeFirst(s.tickMs.count - 300) }
            s.tickLog.append((CACurrentMediaTime(), s.tickMs[s.tickMs.count - 1])); if s.tickLog.count > 900 { s.tickLog.removeFirst(s.tickLog.count - 900) }
            if let str = res as? String, str.contains("\"shot\":\"data:"), let j = Stage.obj(str), let u = j["shot"] as? String { s.gotShot(u) }
            s.cnt += 1
            let dt = Date().timeIntervalSince(s.cntAt)
            if dt >= 1 { s.fps = Double(s.cnt) / dt; s.cnt = 0; s.cntAt = Date() }
            // the preset's own motion reaches the E16 and the screen 20 times a second (never more per ring)
            guard s.n % 3 == 0, let j = Stage.obj(res as? String), let v = j["v"] as? [String: Any] else { return }
            var out: [String: Double] = [:]
            for (k, x) in v { if let d = (x as? NSNumber)?.doubleValue, d.isFinite { out[k] = d } }
            VJ.shared.fromStage(out)
        }
    }

    // MARK: knobs and presets
    static func currentOverride(_ p: Param) -> Double? {
        let vj = VJ.shared
        if p.isSwitch { return vj.sw[p.key] }
        return vj.isOn(p) ? vj.offset[p.key] ?? 0 : 0
    }
    /// a value knob: its offset; a switch: 0 / 1, or nil = the preset alone
    func override(_ p: Param, _ v: Double?) {
        guard ready else { return }
        Recorder.shared.log("ov", ["key": p.key, "v": v.map { $0 as Any } ?? NSNull()])      // VJ4
        run("vj.ov(\(Stage.quote(p.key)), \(v.map { String($0) } ?? "null"))")
    }
    func preset(_ x: String, blend: Double = 2) {
        let arg = x == "next" || x == "prev" ? Stage.quote(x) : (Int(x).map(String.init) ?? Stage.quote(x))
        let asked = Recorder.shared.now                                  // VJ4: the sound clock when it was asked
        let gf = Gang.shared.nextFrame                                   // v15: the source frame it is first drawn in
        js("vj.preset(\(arg), \(blend))") { [weak self] s in
            guard let j = Stage.obj(s) else { vlog("error", "preset \(x): no answer from the page"); return }
            if let e = j["error"] as? String { vlog("error", "preset \(x): \(e)") }
            self?.readPreset(j)
            Recorder.shared.log("preset", ["name": VJ.shared.preset, "blend": blend], at: asked, gangFrame: gf)
            for p in VJ.shared.hooked { self?.override(p, Stage.currentOverride(p)) }
            if Gang.shared.screen { Warm.shared.begin() }                // v15: the new neighbours compiled before they are needed
        }
    }
    private func readPreset(_ j: [String: Any]) {
        let vj = VJ.shared
        guard let name = j["name"] as? String else { return }
        vj.preset = name
        vlog("preset", "\(name) (\(((j["ix"] as? NSNumber)?.intValue ?? 0) + 1) of \((j["count"] as? NSNumber)?.intValue ?? 0))")
        vj.presetIx = (j["ix"] as? NSNumber)?.intValue ?? 0
        vj.presetCount = (j["count"] as? NSNumber)?.intValue ?? 0
        UserDefaults.standard.set(name, forKey: "preset")
        Library.shared.played(name)                                // VJ3: the history (Browser.swift)
    }

    // MARK: LIVE on the second display
    var otherScreen: NSScreen? {
        let main = NSApp.windows.first { $0.isVisible && $0 !== liveWindow }?.screen ?? NSScreen.main
        return NSScreen.screens.first { $0 != main } ?? (NSScreen.screens.count > 1 ? NSScreen.screens[1] : nil)
    }
    func setLive(_ on: Bool) {
        if on == live { return }
        if on {
            guard let sc = otherScreen else { return }
            let w = NSWindow(contentRect: sc.frame, styleMask: [.borderless], backing: .buffered, defer: false, screen: sc)
            w.level = .normal
            w.backgroundColor = .black
            w.collectionBehavior = [.fullScreenAuxiliary, .canJoinAllSpaces]
            w.isReleasedWhenClosed = false
            web.removeFromSuperview()
            web.frame = NSRect(origin: .zero, size: sc.frame.size)
            web.autoresizingMask = [.width, .height]
            w.contentView = web
            w.setFrame(sc.frame, display: true)
            w.orderFrontRegardless()
            liveWindow = w
            live = true
        } else {
            liveWindow?.contentView = NSView()
            liveWindow?.orderOut(nil); liveWindow = nil
            if let h = home { web.frame = h.bounds; web.autoresizingMask = [.width, .height]; h.addSubview(web) }
            live = false
        }
    }

    // MARK: helpers
    func run(_ code: String) { web.evaluateJavaScript(code, completionHandler: nil) }
    /// an async function body (may await); done gets its value (nil on an error)
    func callAsync(_ body: String, _ args: [String: Any], _ done: @escaping (Any?) -> Void) {
        web.callAsyncJavaScript(body, arguments: args, in: nil, in: .page) { r in
            switch r { case .success(let v): done(v); case .failure: done(nil) }
        }
    }
    private func js(_ code: String, _ done: @escaping (String) -> Void) {
        web.evaluateJavaScript(code) { r, _ in if let s = r as? String { done(s) } }
    }
    static func quote(_ s: String) -> String {
        let d = (try? JSONSerialization.data(withJSONObject: [s])) ?? Data("[\"\"]".utf8)
        let a = String(decoding: d, as: UTF8.self)
        return String(a.dropFirst().dropLast())
    }
    static func obj(_ s: String?) -> [String: Any]? {
        guard let s, let d = s.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }
}

/// the stage inside the main window (the web view itself; while LIVE it is on the other display and this shows a note)
struct StageHost: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.black.cgColor
        let s = Stage.shared
        s.home = v
        if !s.live { s.web.frame = v.bounds; s.web.autoresizingMask = [.width, .height]; v.addSubview(s.web) }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}
