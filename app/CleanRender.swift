// CleanRender.swift (v15, 20.12.2026): RENDER CLEAN TAKE and the WARM-UP.
// Live, a frame the page cannot give in time is written as the one before (the length never drifts, but those frames repeat):
// 18 of 249 under load in v8, 16 at three preset switches in v14 (a preset compiles its shaders when it loads). Drops can never be
// zero live, so the ganged take keeps its event list, and the CLEAN TAKE draws it again OFFLINE, frame by frame, as fast as the Mac
// can, waiting for every frame: the same frame count, no repeated frame. It is the offline 1/25 s path of VJ4 (web/take_render.html,
// the page tools/take_render.py drives in Chrome), here inside the app: a hidden web view loads the same page through the vjclean://
// scheme (the page, the take's event list and wav), the page packs each frame with rec.js (NV12, or BGRA + alpha) and sends it over
// a socket to an offline FrameWriter (FrameIO.swift). "<take> clean.mov": same codec, size, rate and time code as the take.
// Presets that never draw the same twice (web/nonrepeatable_presets.json) are named in the line: their clean take is clean but
// not the same picture as the live one.
// WARM (Warm): while the GANG screen is open and nothing records, the presets he is likely to switch to (favourites, history, the
// five either side of the one playing) are compiled once in another hidden web view (web/warm.html). WebKit keeps compiled shaders
// for the whole app, so the stage's switch to a warmed preset costs about 15-22 ms instead of 170-250 ms (measured, v15).
import Foundation
import WebKit
import AppKit
import CoreMedia
import SwiftUI

/// serves the app's web folder and one take's folder to the hidden page (fetch needs a real origin; file:// gives none)
final class CleanScheme: NSObject, WKURLSchemeHandler {
    var takeDir = ""
    func webView(_ w: WKWebView, start t: WKURLSchemeTask) {
        guard let u = t.request.url else { return }
        let path = u.path
        var data: Data?
        if t.request.httpMethod == "POST" { data = Data() }                 // the page's /log /done /fail: nothing to keep
        else if path.hasPrefix("/take/") { data = try? Data(contentsOf: URL(fileURLWithPath: takeDir).appendingPathComponent(String(path.dropFirst(6)))) }
        else if let web = Bundle.main.resourceURL?.appendingPathComponent("web") { data = try? Data(contentsOf: web.appendingPathComponent(String(path.dropFirst()))) }
        let ext = (path as NSString).pathExtension.lowercased()
        let mime = ["html": "text/html", "js": "text/javascript", "json": "application/json", "wav": "audio/wav"][ext] ?? "application/octet-stream"
        let r = HTTPURLResponse(url: u, statusCode: data == nil ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": mime])
        if let r { t.didReceive(r) }
        t.didReceive(data ?? Data())
        t.didFinish()
    }
    func webView(_ w: WKWebView, stop t: WKURLSchemeTask) {}
}

/// a hidden web view that keeps drawing (a window far off screen, occlusion detection off: as the stage behind other windows)
private func hiddenWeb(_ cfg: WKWebViewConfiguration) -> (WKWebView, NSWindow) {
    let w = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 320, height: 180), styleMask: [.borderless], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    w.ignoresMouseEvents = true
    let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 180), configuration: cfg)
    let sel = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
    if web.responds(to: sel) {
        typealias F = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(web.method(for: sel), to: F.self)(web, sel, false)
    }
    w.contentView = web
    w.orderFrontRegardless()
    w.orderBack(nil)
    return (web, w)
}

final class CleanRender: ObservableObject {
    static let shared = CleanRender()
    @Published private(set) var running = false
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    @Published private(set) var line = ""
    @Published private(set) var failed = false
    @Published private(set) var out = ""
    @Published private(set) var result: [String: Any] = [:]

    private let scheme = CleanScheme()
    private let sock = FrameSocket(label: "vjmantra.clean.net")
    private var fw: FrameWriter?                          // the socket's queue (offline: each frame written before the next is read)
    private var web: WKWebView?
    private var win: NSWindow?
    private var poll: Timer?
    private var t0 = Date()
    private var run = 0
    private var nonrep: [String] = []

    func prepare() {
        sock.onFrame = { [weak self] d in self?.fw?.write(d) }
        sock.onClose = { [weak self] in self?.closed() }
        sock.onFail = { [weak self] m in DispatchQueue.main.async { self?.line = m } }
        sock.listen()
    }
    func toggle(_ path: String) -> String? { if running { cancel(); return nil }; return start(path) }

    func start(_ path: String) -> String? {
        guard !running else { return "already rendering" }
        guard !VideoRec.shared.recording else { return "stop the recording first" }
        guard sock.port != 0 else { prepare(); return "the clean-take socket is not ready yet: try again in a second" }
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)), let t = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              t["format"] as? String == "vjmantra-gang-1" else { return "no ganged take at \(path)" }
        let num = (t["fps_num"] as? Int) ?? 25, den = (t["fps_den"] as? Int) ?? 1, frames = (t["frames"] as? Int) ?? 0
        let sz = ((t["size"] as? String) ?? "1920x1080").split(separator: "x").compactMap { Int($0) }
        let W = sz.count == 2 ? sz[0] : 1920, H = sz.count == 2 ? sz[1] : 1080
        let codec = (t["codec"] as? String) ?? "prores"
        let tc = StartTimecode(frames: Int32((t["start_tc_frames"] as? Int) ?? 0), quanta: (t["tc_quanta"] as? Int) ?? Int((Double(num) / Double(den)).rounded()),
                               dropFrame: (t["tc_drop"] as? Bool) ?? false)
        let base = path.hasSuffix(".events.json") ? String(path.dropLast(".events.json".count)) : (path as NSString).deletingPathExtension
        let outPath = base + " clean.mov"
        var fail = ""
        let dur = CMTime(value: CMTimeValue(den), timescale: CMTimeScale(num))
        guard let w = FrameWriter(url: URL(fileURLWithPath: outPath), codec: codec, W: W, H: H, dur: dur, realtime: false, tc: tc, failure: &fail) else { return fail }
        w.limit = frames
        fw = w
        nonrep = (t["nonrepeatable_presets_used"] as? [String]) ?? []
        run += 1
        running = true; failed = false; done = 0; total = frames; out = outPath; result = [:]; t0 = Date()
        line = "clean take: starting"
        scheme.takeDir = (path as NSString).deletingLastPathComponent
        let cfg = WKWebViewConfiguration()
        cfg.setURLSchemeHandler(scheme, forURLScheme: "vjclean")
        let (v, win) = hiddenWeb(cfg)
        web = v; self.win = win
        let enc = { (s: String) in s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "&?=+"))) ?? s }
        let q = "gang=1&take=/take/\(enc((path as NSString).lastPathComponent))&wav=/take/\(enc((t["wav"] as? String) ?? ""))&w=\(W)&h=\(H)"
            + "&rec=\(sock.port)&alpha=\(codec == "prores4444" ? 1 : 0)&key=\((t["key"] as? Bool) == true ? 1 : 0)"
        if let u = URL(string: "vjclean://app/take_render.html?" + q) { v.load(URLRequest(url: u)) }
        let me = run
        poll?.invalidate()
        poll = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.check(me) }
        return nil
    }
    private func check(_ me: Int) {
        guard run == me, running, let web else { return }
        web.evaluateJavaScript("JSON.stringify({s: window.VJClean ? VJClean.status() : '', f: window.__failed || ''})") { [weak self] r, _ in
            guard let self, self.run == me, self.running, let j = Stage.obj(r as? String) else { return }
            if let f = j["f"] as? String, !f.isEmpty { self.fail("the page: " + f); return }
            if let s = Stage.obj(j["s"] as? String), let k = s["k"] as? Int {
                self.done = max(0, k)
                let el = Date().timeIntervalSince(self.t0)
                self.line = String(format: "clean take: frame %d of %d (%.0f fps)", self.done, self.total, Double(self.done) / max(0.1, el))
            }
        }
    }
    private func fail(_ m: String) {
        failed = true; line = "clean take stopped: " + m
        teardown()
        let w = fw; fw = nil
        DispatchQueue.global().async { w?.cancel() }
        running = false
    }
    func cancel() {
        guard running else { return }
        fail("stopped by hand")
    }
    /// the socket's queue: the page closed its socket after the last frame
    private func closed() {
        guard let w = fw else { return }
        fw = nil
        let reps = w.repeats.count, wr = w.written, want = w.limit
        w.finish { [weak self] ok, e in
            DispatchQueue.main.async {
                guard let self else { return }
                let secs = Date().timeIntervalSince(self.t0)
                self.result = ["ok": ok && wr == want && reps == 0, "frames": wr, "asked": want, "repeated": reps, "seconds": secs, "file": self.out,
                               "nonrepeatable_presets_used": self.nonrep]
                if !ok { self.failed = true; self.line = "the clean take did not close: " + e }
                else if wr < want { self.failed = true; self.line = "clean take: only \(wr) of \(want) frames arrived" }
                else {
                    self.line = "clean take: \(wr) frames, \(reps) repeated, \(Int(secs)) s" + (self.nonrep.isEmpty ? "" : " · not repeatable: " + self.nonrep.joined(separator: ", "))
                }
                self.done = wr
                self.teardown()
                self.running = false
            }
        }
    }
    private func teardown() {
        poll?.invalidate(); poll = nil
        web?.stopLoading(); web?.removeFromSuperview(); web = nil
        win?.orderOut(nil); win = nil
    }
    var json: [String: Any] {
        ["running": running, "done": done, "total": total, "line": line, "failed": failed, "file": out, "result": result, "port": Int(sock.port)]
    }
}

final class Warm: NSObject, ObservableObject, WKNavigationDelegate {
    static let shared = Warm()
    @Published private(set) var line = ""
    @Published private(set) var count = 0
    private var web: WKWebView?
    private var win: NSWindow?
    private var ready = false
    private var busy = false
    private var queue: [String] = []
    private var seen = Set<String>()
    private var ms: [Int] = []

    /// add the likely next presets and go on warming (only while nothing records)
    func begin() {
        guard Stage.shared.ready else { return }
        let names = Stage.shared.names
        let lib = Library.shared
        var want = lib.favourites.sorted() + lib.history
        if let i = names.firstIndex(of: VJ.shared.preset), !names.isEmpty {
            for d in [1, -1, 2, -2, 3, -3, 4, -4, 5, -5] { want.append(names[((i + d) % names.count + names.count) % names.count]) }
        }
        for n in want where !seen.contains(n) && !queue.contains(n) { queue.append(n) }
        if web == nil {
            let cfg = WKWebViewConfiguration()
            cfg.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
            let (v, w) = hiddenWeb(cfg)
            v.navigationDelegate = self
            web = v; win = w
            if let dir = Bundle.main.resourceURL?.appendingPathComponent("web") { v.loadFileURL(dir.appendingPathComponent("warm.html"), allowingReadAccessTo: dir) }
        } else { step() }
    }
    func webView(_ w: WKWebView, didFinish _: WKNavigation!) { ready = true; step() }
    private func step() {
        guard ready, !busy, let web else { return }
        if VideoRec.shared.recording || CleanRender.shared.running {
            if !queue.isEmpty { line = "warm-up waits: \(queue.count) to go after the take" }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.step() }
            return
        }
        guard let n = queue.first else {
            let avg = ms.isEmpty ? 0 : ms.reduce(0, +) / ms.count
            line = "\(count) visualizations warmed (compiled before the take, \(avg) ms each): switching to them hardly stops the picture"
            return
        }
        queue.removeFirst(); seen.insert(n); busy = true
        line = "warming \(count + 1) of \(count + 1 + queue.count): \(n)"
        web.evaluateJavaScript("warm(\(Stage.quote(n)))") { [weak self] r, _ in
            guard let self else { return }
            self.busy = false
            if let s = r as? String, let v = Int(s) { self.count += 1; self.ms.append(v) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.step() }
        }
    }
    var json: [String: Any] { ["warmed": count, "waiting": queue.count, "line": line] }
}
