// Api.swift: the API door of VJ Mantra (VJ2, 19.12.2026). HTTP on 127.0.0.1:8977 (registered in APPS AND SERVERS.md; the next
// free one up to 8990 when taken; the port is written to ~/.mantra/vjmantra_api.json). JSON in, JSON out. The server part is the
// one of Application Audio Mixer's Api.swift (through LightShow's). Everything the E16 can do, the API can do, and an API
// change shows on the hardware like any other change (one state, Params.swift). The client: tools/vjmantra (private repo).
import Foundation
import AppKit
import Network
import QuartzCore

final class Api {
    static let shared = Api()
    private var listener: NWListener?
    private(set) var port: UInt16 = 8977
    private let q = DispatchQueue(label: "vjmantra.api")

    func start(_ p: UInt16 = 8977) {
        port = p
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: p)!)
        guard let l = try? NWListener(using: params) else { if p < 8990 { start(p + 1) }; return }
        l.stateUpdateHandler = { [weak self] st in
            switch st {
            case .ready:
                let dir = NSString(string: "~/.mantra").expandingTildeInPath
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                try? "{\"port\": \(p), \"pid\": \(ProcessInfo.processInfo.processIdentifier)}".write(toFile: dir + "/vjmantra_api.json", atomically: true, encoding: .utf8)
            case .failed:
                l.cancel()
                if p < 8990 { self?.start(p + 1) }
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] c in self?.serve(c) }
        l.start(queue: q)
        listener = l
    }

    private func serve(_ c: NWConnection) { c.start(queue: q); read(c, Data()) }

    private func read(_ c: NWConnection, _ have: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, err in
            guard let self = self else { return }
            var buf = have
            if let d = data { buf.append(d) }
            if let r = self.parse(buf) {
                // v16 DEBUG LAYER: the door never hangs with the main thread. /debug/health and /debug/log answer here; every other
                // route waits for the main thread at most Debug.patience seconds, then says how long the main thread has been busy
                let t0 = CACurrentMediaTime()
                if let quick = Debug.shared.offMain(r) { self.send(c, quick); return }
                if r.method == "POST" && r.path == "/pitch/analyze" {             // v17: a file through the ear, never on the main thread
                    DispatchQueue.global(qos: .userInitiated).async {
                        let b = r.body
                        guard let path = b["path"] as? String else { self.send(c, Debug.json(["ok": false, "error": "path?"], 400)); return }
                        let j = Ear.analyse(path: path, seconds: b["seconds"] as? Double ?? 60, every: b["every"] as? Double ?? 0.05,
                                            aRef: b["a_ref"] as? Double ?? 440, steady: b["steady"] as? Bool ?? true)
                        self.send(c, Debug.json(j, (j["ok"] as? Bool ?? false) ? 200 : 400))
                    }
                    return
                }
                let box = ReplyBox(), sem = DispatchSemaphore(value: 0)
                DispatchQueue.main.async {
                    if r.path == "/debug" || r.path.hasPrefix("/debug/") { Debug.shared.route(r) { box.set($0); sem.signal() } }
                    else { let (code, body) = self.route(r); box.set(Debug.Reply(code: code, body: body)); sem.signal() }
                }
                DispatchQueue.global(qos: .userInitiated).async {
                    let limit = Debug.patience(r)
                    var rep: Debug.Reply
                    if sem.wait(timeout: .now() + limit) == .timedOut {
                        let busy = Heart.age
                        rep = Debug.json(["ok": false, "route": "\(r.method) \(r.path)", "main_busy_s": (busy * 100).rounded() / 100,
                                          "error": busy > 1 ? "main thread busy \(Int(busy.rounded())) s" : "no answer in \(Int(limit)) s"], 503)
                        DebugLog.shared.add("hang", "\(r.method) \(r.path): \(busy > 1 ? "main thread busy \(Int(busy.rounded())) s" : "no answer in \(Int(limit)) s")", place: "Api.swift:door")
                    } else { rep = box.get() ?? Debug.json(["ok": false], 500) }
                    if !(r.method == "GET" && (r.path == "/state" || r.path == "/debug/state" || r.path == "/launchkey" || r.path == "/record" || r.path == "/gang/clean")) {
                        DebugLog.shared.add("api", "\(r.method) \(r.path) \(rep.code) \(Int((CACurrentMediaTime() - t0) * 1000)) ms", place: "Api.swift:door")
                    }
                    self.send(c, rep)
                }
            } else if err != nil || done || buf.count > (8 << 20) { c.cancel() }
            else { self.read(c, buf) }
        }
    }

    struct Req { var method: String; var path: String; var query: [String: String]; var body: [String: Any] }
    final class ReplyBox { private let l = NSLock(); private var r: Debug.Reply?
        func set(_ x: Debug.Reply) { l.lock(); r = x; l.unlock() }; func get() -> Debug.Reply? { l.lock(); defer { l.unlock() }; return r } }
    private func send(_ c: NWConnection, _ r: Debug.Reply) {
        let head = "HTTP/1.1 \(r.code) \(r.code == 200 ? "OK" : "Error")\r\nContent-Type: \(r.type)\r\nContent-Length: \(r.body.count)\r\nConnection: close\r\n\r\n"
        var out = Data(head.utf8); out.append(r.body)
        c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
    }
    /// v16: the whole GET /state for GET /debug/state (Debug.swift adds the rest)
    func stateForDebug() -> [String: Any] { state() }

    private func parse(_ d: Data) -> Req? {
        guard let split = d.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: d[..<split.lowerBound], as: UTF8.self)
        let lines = head.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ").map(String.init)
        guard first.count >= 2 else { return nil }
        var h: [String: String] = [:]
        for l in lines.dropFirst() { if let i = l.firstIndex(of: ":") { h[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces) } }
        let need = Int(h["content-length"] ?? "0") ?? 0
        let body = d[split.upperBound...]
        if body.count < need { return nil }
        var obj: [String: Any] = [:]
        if need > 0, let j = try? JSONSerialization.jsonObject(with: body.prefix(need)) as? [String: Any] { obj = j }
        let comps = URLComponents(string: first[1])
        var qs: [String: String] = [:]
        for i in comps?.queryItems ?? [] { qs[i.name] = i.value ?? "" }
        return Req(method: first[0].uppercased(), path: comps?.path ?? first[1], query: qs, body: obj)
    }

    private func json(_ o: Any, _ code: Int = 200) -> (Int, Data) {
        (code, (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .prettyPrinted])) ?? Data("{}".utf8))
    }
    private func fail(_ m: String, _ code: Int = 400) -> (Int, Data) { json(["ok": false, "error": m], code) }

    private func num(_ x: Any?) -> Double? { (x as? NSNumber)?.doubleValue ?? (x as? String).flatMap(Double.init) }
    private func param(_ r: Req) -> Param? {
        let vj = VJ.shared
        if let id = r.body["id"] as? String {
            if let p = vj.params[id] { return p }
            return vj.current?.knobs.compactMap { $0 }.first { $0.label.lowercased() == id.lowercased() }
        }
        if let k = (r.body["knob"] as? NSNumber)?.intValue, (1...15).contains(k) { return vj.current?.knobs[k - 1] }
        return nil
    }
    private func state() -> [String: Any] {
        var s = VJ.shared.stateJSON()
        s["ok"] = true; s["app"] = APP_NAME; s["version"] = VERSION; s["engine"] = "milkdrop"
        s["fps"] = Stage.shared.fps; s["live"] = Stage.shared.live; s["unresolved"] = Stage.shared.unresolved
        s["recording"] = VideoRec.shared.json; s["audio"] = Audio.shared.json
        s["layers"] = Layers.shared.json
        s["launchkey"] = ["connected": Launchkey.shared.connected, "name": Launchkey.shared.name]
        s["pitch"] = Ear.shared.json; s["blocks"] = Blocks.shared.json; s["docks"] = Dock.shared.json
        var ins = Instrument.shared.json; ins["list"] = nil; s["instrument"] = ins
        s["e16"] = ["state": E16Link.shared.state, "connected": E16Link.shared.connected, "holder": E16Owner.holderName() ?? ""]
        return s
    }

    private func route(_ r: Req) -> (Int, Data) {
        let vj = VJ.shared
        switch (r.method, r.path) {
        case ("GET", "/"):
            return json(["ok": true, "app": APP_NAME, "version": VERSION, "debug": "GET /debug lists the debugging layer (v16)", "routes": [
                "GET /state": "engine, page, every knob of the page (value, on, offset, ring), preset, audio, E16, recording",
                "GET /params": "the 15 fixed knobs (VJ3): id, OLED label, screen word, hover help, needs, kind, range (e16_pages.json 'fixed')",
                "GET /presets": "every preset name",
                "GET /e16": "what the E16 shows (title, labels, rings) and the last messages both ways",
                "POST /set": "{id: key|label | knob: 1-15, value} the value (a knob: the offset that brings the preset there)",
                "POST /toggle": "{id | knob} the knob on / off (a switch: flips)",
                "POST /clear": "{id | knob} back to the preset's own value (offset forgotten, knob off, switch let go): the double click",
                "POST /page": "no pages since VJ3 (Marko 18:25): answers the one set of 15",
                "GET /layers": "the layers (image, pattern, text): on, way milk|top, size, x, y, opacity, edge",
                "POST /layers": "{layer: 'image'|'pattern'|'text', path?: file, on?, way?, size?, x?, y?, opacity?, edge?, text?, clear?: true}",
                "GET /library": "favourites (names), history (last 50, newest first), where back/forward stands",
                "POST /favourite": "{name?: '...' (default: the one playing), on?: true|false (default: flip)}",
                "POST /history": "{step: -1 (back) | 1 (forward)}",
                "POST /search": "{do: 'open'|'close'|'load'} | {move: n} | {query: '...'}: the search overlay (knob 16 PUSH opens it)",
                "POST /preset": "{name: '...' | 'next' | 'prev' | index: n, blend?: seconds}",
                "POST /e16": "{turn: knob 1-16, steps: n} | {push: knob 1-16}: the same path as the hardware (16 turn = visualization or, search open, the selection; 16 push = search open / load)",
                "POST /audio": "{source?: 'dev:<uid>' | 'app:<bundle>', output?: uid | '', gain?, through?}",
                "GET /audio": "the inputs, outputs and apps with sound",
                "POST /live": "{on: true|false} the stage full screen on the other display",
                "POST /engine": "{engine: 'milkdrop'} (pattern: the VJ5 web module is not in the app yet: 501)",
                "POST /mutate": "(pattern engine, not in the app yet: 501)",
                "POST /record": "v8 RECORDER: {on?: true|false (default: flip), layers?: {visualization, pattern, image, text: bool}, size?: '1920x1080'|'1280x720', fps?: 25|30|50|60, format?: 'prores'|'h264'|'prores4444', key?: bool (4444: black is see-through), take?: bool} the file from the chosen layers only, into ~/Movies/VJ Mantra/. GET /record: the state (seconds, written, dropped, file)",
                "GET /gang": "v15 GANG: the SOURCE (file, fps, frames, time code, IN / OUT, position), GANG, the warm-up, the clean take",
                "POST /gang": "{screen?: bool, open?: path, ganged?: bool, in?: frame, out?: frame (exclusive), seek?: frame, step?: n, play?: bool, warm?: true}. With GANG on, POST /record records on the source's frames, IN to OUT",
                "POST /gang/clean": "{take?: path of a .events.json (default: the last take), on?: false = stop}: RENDER CLEAN TAKE, '<take> clean.mov'. GET /gang/clean: progress",
                "GET /transition": "v14: the transition between visualizations: kind, len, unit s|f, frames, seconds, dir, swipeIn, luma, softness, invert, white",
                "POST /transition": "{kind?: cut|blend|fade|swipe|slide|fadecolour|luma, len?, unit?: s|f, dir?: left|right|up|down, swipeIn?, luma?, softness?, invert?, white?}",
                "GET /launchkey": "v10: the Novation Launchkey: connected, name, shift, the last control, knobs, pads (light colours), the last messages",
                "POST /launchkey": "{bytes: [0xB0, 85, 64], port?: 0 keys | 1 DAW} the same path as the hardware | {press: 'knob 3'|'pad 12'|'key 60'|'shift'|'mod', value?}",
                "GET /pitch": "v17 THE EAR: what plays now: note (A4), hz, cents, confidence 0..1, chord (C, Am7, C/E, or the note), root, quality, notes [], bass, key (last ~25 s), mine (his instrument is in it), on, a_ref",
                "POST /pitch": "{on?: bool, a_ref?: 400-480, steady?: bool (STEADY: a name held 0.6 s, a new one must win clearly; false = FAST)}",
                "POST /pitch/analyze": "{path, seconds?: 60, every?: 0.05, a_ref?, steady?: true} a sound file through the same code as live: timeline, steady (the answer most shown in the second half), cents_median",
                "GET /instrument": "v18 INSTRUMENT: list (AU instruments, Built-in piano first), current, latency_ms, buffer, keys_play, feeds, feed_amount, volume, output, sounding notes, level, window, record",
                "POST /instrument": "{scan?, load?: name|id|index, keys_play?, feeds?, feed_amount?, volume?, output?: uid|''(the Mac's)|'none'(silent), buffer?: 64|128|256|512, window?: bool, on?: note|[notes], off?: note|[notes], velocity?, cc?: [n, v], panic?: true, record?: {path, seconds}}",
                "GET /blocks": "v17 the native panels: order, folded, shown. POST /blocks {fold?: id, open?: id, move?: id, before?: id, shown?: bool}",
                "POST /take": "{on: true|false, name?} a take: take.wav + take.json (every knob move, preset change, gain, layer change on the sound clock) in /Volumes/EXT_1TB/VJ_MANTRA/takes/<stamp>; render it with tools/take_render.py. GET /record: the state",
            ]])
        case ("GET", "/state"): return json(state())
        case ("GET", "/pitch"): var j = Ear.shared.json; j["ok"] = true; return json(j)
        case ("POST", "/pitch"): return json(Ear.shared.route(r.body))
        case ("GET", "/instrument"): var j = Instrument.shared.json; j["ok"] = true; return json(j)
        case ("POST", "/instrument"): return json(Instrument.shared.route(r.body))
        case ("GET", "/layout"): var j = Dock.shared.json; j["ok"] = true; return json(j)      // v21 (DockPanels.swift)
        case ("GET", "/layouts"): return json(Dock.shared.layoutsJSON)
        case ("POST", "/layout"): return json(Dock.shared.route(r.body))
        case ("GET", "/blocks"): var j = Blocks.shared.json; j["ok"] = true; return json(j)
        case ("POST", "/blocks"):
            let bl = Blocks.shared, b = r.body
            if let id = b["fold"] as? String { bl.fold(id, true) }
            if let id = b["open"] as? String { bl.fold(id, false) }
            if let id = b["move"] as? String, let t = b["before"] as? String { bl.move(id, before: t) }
            if let v = b["shown"] as? Bool { bl.shown = v }
            var j = bl.json; j["ok"] = true; return json(j)
        case ("GET", "/params"): return json(["ok": true, "live_pages": VJ.livePages, "pages": vj.paramsJSON()])
        case ("GET", "/e16"): var j = E16Link.shared.json; j["ok"] = true; return json(j)
        case ("GET", "/presets"):
            return json(["ok": true, "count": vj.presetCount, "current": vj.preset, "index": vj.presetIx, "names": Stage.shared.names])
        case ("POST", "/set"):
            guard let p = param(r) else { return fail("no such knob; GET /params") }
            guard let v = num(r.body["value"]) else { return fail("value?") }
            vj.set(p, to: v, source: "api")
            return json(state())
        case ("POST", "/toggle"):
            guard let p = param(r) else { return fail("no such knob; GET /params") }
            vj.toggle(p, source: "api"); return json(state())
        case ("POST", "/clear"):
            guard let p = param(r) else { return fail("no such knob; GET /params") }
            vj.reset(p, source: "api")                           // the same as a double click on the screen knob
            return json(state())
        case ("POST", "/page"):
            if let n = (r.body["n"] as? NSNumber)?.intValue { vj.goPage(n - 1) }
            else if let s = (r.body["step"] as? NSNumber)?.intValue { vj.goPage(vj.page + s) }
            return json(state())
        case ("POST", "/preset"):
            let blend = num(r.body["blend"]) ?? 2
            if let i = (r.body["index"] as? NSNumber)?.intValue { Stage.shared.preset(String(i), blend: blend) }
            else if let n = r.body["name"] as? String { Stage.shared.preset(n, blend: blend) }
            else { return fail("name or index?") }
            return json(["ok": true, "asked": r.body["name"] ?? r.body["index"] ?? ""])
        case ("POST", "/e16"):
            if let k = (r.body["turn"] as? NSNumber)?.intValue, (1...16).contains(k) {
                let steps = (r.body["steps"] as? NSNumber)?.intValue ?? 1
                let v = UInt8(steps >= 0 ? min(8, steps) : 128 + max(-8, steps))
                for _ in 0..<max(1, abs(steps) / 8) { E16Link.shared.inject([0xB0, UInt8(k), v]) }
            } else if let k = (r.body["push"] as? NSNumber)?.intValue, (1...16).contains(k) {
                E16Link.shared.inject([0x90, UInt8(k - 1), 127])
            } else { return fail("{turn: 1-16, steps} | {push: 1-16}") }
            var j = state(); j["e16_shows"] = E16Link.shared.json
            return json(j)
        case ("GET", "/audio"):
            return json(["ok": true, "now": Audio.shared.json,
                         "inputs": Audio.devices(input: true).map { ["uid": $0.uid, "name": $0.name] },
                         "outputs": Audio.devices(input: false).map { ["uid": $0.uid, "name": $0.name] },
                         "apps": Audio.soundApps().map { ["bundle": $0.0, "name": $0.1] }])
        case ("POST", "/audio"):
            let a = Audio.shared
            if let s = r.body["source"] as? String { a.setSource(s) }
            if let o = r.body["output"] as? String { a.setOutput(o) }
            if let g = num(r.body["gain"]) { a.gain = max(0, min(8, g)) }
            if let t = num(r.body["through"]) { a.through = max(0, min(1, t)) }
            return json(["ok": true, "audio": a.json])
        case ("POST", "/live"):
            Stage.shared.setLive((r.body["on"] as? Bool) ?? !Stage.shared.live)
            return json(["ok": true, "live": Stage.shared.live, "screens": NSScreen.screens.count])
        case ("GET", "/library"): var j = Library.shared.json; j["ok"] = true; return json(j)
        case ("POST", "/favourite"):
            let lib = Library.shared, n = (r.body["name"] as? String) ?? vj.preset
            guard Stage.shared.names.contains(n) else { return fail("no such visualization; GET /presets") }
            if let on = r.body["on"] as? Bool { lib.setFavourite(n, on) } else { lib.toggleFavourite(n) }
            var j = lib.json; j["ok"] = true; j["name"] = n; j["favourite"] = lib.isFavourite(n); return json(j)
        case ("POST", "/history"):
            let s = (r.body["step"] as? NSNumber)?.intValue ?? -1
            let to = Library.shared.walk(s)
            var j = Library.shared.json; j["ok"] = to != nil; j["to"] = to ?? ""; return json(j)
        case ("POST", "/search"):
            let ui = UIState.shared
            if let f = (r.body["filter"] as? String).flatMap({ s in BrowseFilter.allCases.first { $0.rawValue.lowercased() == s.lowercased() } }) {
                if !ui.search { ui.open() }; ui.filter = f; ui.filtered()
            }
            if let q = r.body["query"] as? String { if !ui.search { ui.open() }; ui.query = q; ui.filtered() }
            if let m = (r.body["move"] as? NSNumber)?.intValue { if !ui.search { ui.open() }; ui.move(by: m) }
            switch r.body["do"] as? String ?? "" {
            case "open": ui.open()
            case "close": ui.close()
            case "load": if ui.search { ui.load() }
            default: break
            }
            vj.touch(source: "api")
            let n = Stage.shared.names
            return json(["ok": true, "open": ui.search, "query": ui.query, "filter": ui.filter.rawValue, "shown": ui.shown.count,
                         "selected": ui.selected.map { n.indices.contains($0) ? n[$0] : "" } ?? "", "preset": vj.preset])
        case ("POST", "/engine"):
            let e = (r.body["engine"] as? String) ?? (r.body["name"] as? String) ?? ""
            if e == "milkdrop" { return json(state()) }
            return fail("engine 'milkdrop' only: the pattern engine (VJ5 web module) is not in the app yet", 501)
        case ("POST", "/record"): return json(VideoRec.shared.route(r.body))
        case ("GET", "/record"): var j = VideoRec.shared.json; j["ok"] = true; return json(j)
        case ("GET", "/gang"): return json(Gang.shared.route([:]))
        case ("POST", "/gang"): return json(Gang.shared.route(r.body))
        case ("POST", "/gang/clean"):
            let path = (r.body["take"] as? String).map { ($0 as NSString).expandingTildeInPath } ?? VideoRec.shared.lastTake
            if (r.body["on"] as? Bool) == false { CleanRender.shared.cancel(); return json(["ok": true, "clean": CleanRender.shared.json]) }
            if let e = CleanRender.shared.start(path) { return fail(e) }
            return json(["ok": true, "clean": CleanRender.shared.json])
        case ("GET", "/gang/clean"): return json(["ok": true, "clean": CleanRender.shared.json])
        case ("GET", "/transition"): return json(Transition.shared.route([:]))
        case ("POST", "/transition"): return json(Transition.shared.route(r.body))
        case ("GET", "/launchkey"): var j = Launchkey.shared.json; j["ok"] = true; return json(j)
        case ("POST", "/launchkey"):
            let lk = Launchkey.shared
            if let b = r.body["bytes"] as? [NSNumber] { lk.message(b.map { UInt8(truncatingIfNeeded: $0.intValue) }, port: (r.body["port"] as? NSNumber)?.intValue ?? 1, source: "novation-api") }
            else if let c = r.body["press"] as? String { lk.press(c, value: (r.body["value"] as? NSNumber)?.intValue ?? 127, source: "novation-api") }
            else { return fail("{bytes, port?} | {press, value?}") }
            var j = lk.json; j["ok"] = true; j["help"] = HelpLine.shared.line.map { "\($0.device) · \($0.name): \($0.what): \($0.value)" } ?? ""
            return json(j)
        case ("POST", "/take"):
            let want = (r.body["on"] as? Bool) ?? !Recorder.shared.recording
            if want { if let e = Recorder.shared.start(name: r.body["name"] as? String) { return fail(e) } ; return json(["ok": true, "recording": Recorder.shared.json]) }
            return json(Recorder.shared.stop())
        case ("GET", "/take"): return json(["ok": true, "recording": Recorder.shared.json])
        case ("POST", "/mutate"):
            return fail("not in the app yet: VJ5 (pattern engine, mutate)", 501)
        case (_, let p) where p.hasPrefix("/layers"):              // VJ8 (agentqueue120): Layers.swift answers its own route
            return Layers.shared.route(r.method, r.path, r.body).map { json($0) } ?? fail("unknown layers route; GET /layers", 404)
        default: return fail("unknown route; GET / lists them", 404)
        }
    }
}
