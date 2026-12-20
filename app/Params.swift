// Params.swift: ONE state for every knob (VJ2, 19.12.2026). Marko: "a two-way street. If it turns something automatically
// there, then my E16 hardware is moving. If I'm moving my hardware, I can see a reflection of it right inside this application."
// Every parameter has one value here; the hardware, the on-screen E16, the preset's own motion and the API all write it, and
// the stage, the device's rings and OLED and the on-screen E16 all follow it.
// The pages come from e16_pages.json (VJ_MANTRA_PRIVATE tools/pages.py, the table of VJ1), bundled in web/.
// A value knob holds an OFFSET that the stage adds to what the preset computes (0 = the preset alone); the value shown is the
// one the preset ended its frame with, after the offset (the engine reads it back every frame). PUSH = the offset on / off
// (kept while off). A switch (kind "b") holds 0 / 1 or nothing (the preset alone); its PUSH flips it.
import Foundation
import SwiftUI

struct Param: Identifiable {
    let key: String, v: String, label: String, kind: String, what: String
    let lo: Double, hi: Double, def: Double
    /// VJ3: the plain word on screen (the 4-letter `label` is the hardware OLED's only), the hover line, and the knob that must be
    /// above 0 for this one to show (Echo size and Echo mirror need Echo): dimmed on screen and on the device while it is 0
    var word = "", help = "", needs = ""
    var id: String { key }
    var isSwitch: Bool { kind == "b" }
    /// one click of the E16 (or one API step): 1/200 of the range, one whole step for counts and modes
    var click: Double { kind == "i" ? 1 : (hi - lo) / 200 }
}

struct Page: Identifiable {
    let n: Int, name: String, colour: [Int]
    let knobs: [Param?]          // 15
    var id: Int { n }
}

final class VJ: ObservableObject {
    static let shared = VJ()
    private(set) var pages: [Page] = []
    private(set) var params: [String: Param] = [:]
    @Published var page = 0
    /// the values the stage reported (after the knobs), per key
    @Published var live: [String: Double] = [:]
    @Published var offset: [String: Double] = [:]
    @Published var on: [String: Bool] = [:]
    @Published var sw: [String: Double] = [:]        // a switch the hand set (absent = the preset alone)
    @Published var preset = ""
    @Published var presetIx = 0
    @Published var presetCount = 0
    /// the OLED's title for a second after a turn ("ZOOM 1.25")
    @Published var flash: (String, Date)?
    /// the last time a hand (the E16, the screen, the API) changed something: the faded controls come back (Views.swift)
    @Published var handAt = Date()
    /// what changed the last value, for GET /state ("e16", "screen", "api", "preset")
    private(set) var lastSource = ""

    init() { load() }

    private func load() {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("web/e16_pages.json"),
              let d = try? Data(contentsOf: url),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let ps = j["params"] as? [[String: Any]], let pg = j["pages"] as? [[String: Any]] else { return }
        var table: [String: [String: Any]] = [:]
        for p in ps { if let k = p["key"] as? String { table[k] = p } }
        // VJ3 (Marko 18:25, the strategy tab): no pages; ONE fixed set of 15 knobs on every preset, the json's "fixed". The 17 pages
        // stay in the json, unused.
        let source: [[String: Any]] = (j["fixed"] as? [String: Any]).map { [["n": 1, "name": $0["name"] ?? "VJ MANTRA", "colour": $0["colour"] ?? [127, 64, 0], "knobs": $0["knobs"] ?? []]] } ?? pg
        for p in source {
            let knobs: [Param?] = (p["knobs"] as? [[String: Any]] ?? []).prefix(15).map { k in
                guard let key = k["key"] as? String, let t = table[key] else { return nil }
                let r = (t["range"] as? String ?? "0..1")
                let parts = r.replacingOccurrences(of: "/", with: "..").components(separatedBy: "..").compactMap { Double($0) }
                let def = (t["default"] as? NSNumber)?.doubleValue ?? 0
                let prm = Param(key: key, v: t["var"] as? String ?? "", label: k["label"] as? String ?? String(key.prefix(4)),
                                kind: t["kind"] as? String ?? "f", what: t["what"] as? String ?? "",
                                lo: parts.first ?? 0, hi: parts.count > 1 ? parts[1] : 1, def: def,
                                word: k["word"] as? String ?? "", help: k["help"] as? String ?? "", needs: k["needs"] as? String ?? "")
                params[key] = prm
                return prm
            }
            pages.append(Page(n: p["n"] as? Int ?? pages.count + 1, name: p["name"] as? String ?? "", colour: p["colour"] as? [Int] ?? [80, 80, 80],
                              knobs: knobs + Array(repeating: nil, count: max(0, 15 - knobs.count))))
        }
    }

    /// VJ3: one set of 15, no pages (Marko 18:25)
    static let livePages = 1
    var current: Page? { pages.indices.contains(page) ? pages[page] : nil }
    /// the parameters the stage hooks (page 1 in v1)
    var hooked: [Param] { pages.prefix(VJ.livePages).flatMap { $0.knobs.compactMap { $0 } } }

    func value(_ p: Param) -> Double { live[p.key] ?? (p.isSwitch ? (sw[p.key] ?? p.def) : p.def + (isOn(p) ? offset[p.key] ?? 0 : 0)) }
    func isOn(_ p: Param) -> Bool { p.isSwitch ? sw[p.key] != nil : (on[p.key] ?? false) }
    /// the ring: how much of it is lit
    func amount(_ p: Param) -> Double { p.hi > p.lo ? max(0, min(1, (value(p) - p.lo) / (p.hi - p.lo))) : 0 }
    /// the knob does nothing now because the one it needs is at 0 (Echo size / Echo mirror while Echo is 0): shown dimmed
    func dimmed(_ p: Param) -> Bool { guard !p.needs.isEmpty, let n = params[p.needs] else { return false }; return value(n) <= 0.001 }

    // MARK: changes (every path comes here: the E16, the screen, the API)
    func turn(knob: Int, steps: Int, source: String) {
        if knob == 15 {                                           // knob 16: the visualization; while the search is open it moves the selection
            if UIState.shared.search { UIState.shared.move(by: steps > 0 ? 1 : -1); lastSource = source; changed(); told(nil, source, index: 15); return }
            stepPreset(steps > 0 ? 1 : -1, source: source); return
        }
        guard let p = current?.knobs[knob] else { return }
        lastSource = source
        if p.isSwitch {                                         // a switch turned: clockwise on, counter-clockwise off
            setSwitch(p, steps > 0 ? 1 : 0)
        } else {
            // the preset's own value (without the hand), the kept offset plus this turn, the sum held inside the range: the offset
            // itself stops at the edge, so turning back answers at once (no dead zone past the end). Off: the hand takes over.
            let d = Double(steps) * p.click
            let base = value(p) - (isOn(p) ? offset[p.key] ?? 0 : 0)
            let v = max(p.lo, min(p.hi, base + (offset[p.key] ?? 0) + d))
            offset[p.key] = v - base; on[p.key] = true
            live[p.key] = v                                       // the ring and the screen move at once, the stage confirms next frame
            Stage.shared.override(p, offset[p.key] ?? 0)
        }
        flash = ("\(p.label) \(VJ.fmt(value(p), p))", Date())
        changed()
        told(p, source, index: knob)
    }
    /// v9: the help line at the top (HelpLine.swift) for a touch from the hardware, the on-screen Launchkey or the API. `control` names
    /// the control on the device that did it (the Launchkey sets it before its call: "knob 3", "Shift + knob 2", "pad 5")
    var control: String?
    private func told(_ p: Param?, _ source: String, index: Int? = nil) {
        let i = index ?? (p.flatMap { q in current?.knobs.firstIndex { $0?.key == q.key } } ?? -1)
        HelpLine.shared.knob(i, p, source: source, control: control)
        control = nil
    }
    func push(knob: Int, source: String) {
        if knob == 15 {                                           // knob 16 PUSH (strategy tab, VJ3): opens the search; open: loads the selection
            lastSource = source
            if UIState.shared.search { UIState.shared.load() } else { UIState.shared.open() }
            changed(); told(nil, source, index: 15); return
        }
        guard let p = current?.knobs[knob] else { return }
        toggle(p, source: source)
    }
    func toggle(_ p: Param, source: String) {
        lastSource = source
        if p.isSwitch { setSwitch(p, value(p) >= 0.5 ? 0 : 1) }
        else {
            let now = !(on[p.key] ?? false), o = offset[p.key] ?? 0
            on[p.key] = now
            if let l = live[p.key] { live[p.key] = l + (now ? o : -o) }
            Stage.shared.override(p, now ? o : 0)
        }
        flash = ("\(p.label) \(isOn(p) ? "ON" : "OFF")", Date())
        changed()
        told(p, source)
    }
    /// an absolute value (API /set): the offset that brings the preset's value there
    func set(_ p: Param, to v: Double, source: String) {
        lastSource = source
        if p.isSwitch { setSwitch(p, v >= 0.5 ? 1 : 0); return }
        let v = max(p.lo, min(p.hi, v))                          // VJ3: never past the range (the stage clamps the sum too)
        let base = value(p) - (isOn(p) ? offset[p.key] ?? 0 : 0)
        offset[p.key] = v - base; on[p.key] = true; live[p.key] = v
        Stage.shared.override(p, v - base)
        changed()
    }
    func clear(_ p: Param) { sw[p.key] = nil; Stage.shared.override(p, nil); changed() }
    /// back to the preset's own value (Marko 18:50: double click; API /clear): the offset forgotten, the knob off, a switch let go
    func reset(_ p: Param, source: String) {
        lastSource = source
        if p.isSwitch { sw[p.key] = nil; live[p.key] = nil; Stage.shared.override(p, nil) }
        else {
            if isOn(p), let l = live[p.key] { live[p.key] = l - (offset[p.key] ?? 0) }
            offset[p.key] = 0; on[p.key] = false
            Stage.shared.override(p, 0)
        }
        flash = ("\(p.label) PRESET", Date())
        changed()
        told(p, source)
    }
    private func setSwitch(_ p: Param, _ v: Double) { sw[p.key] = v; live[p.key] = v; Stage.shared.override(p, v); changed() }
    /// knob 16 (Marko, 19.12.2026 18:25: "encoder 16 steps between visualizations", no parameter pages): one preset per message
    /// from the device, the clicks of a fast turn gathered for 150 ms and loaded once (never 20 presets loading in a row)
    private var presetAcc = 0
    private var presetWork: DispatchWorkItem?
    func stepPreset(_ d: Int, source: String) {
        lastSource = source
        let n = max(1, presetCount)
        presetAcc += d
        let target = ((presetIx + presetAcc) % n + n) % n
        let names = Stage.shared.names
        flash = (names.indices.contains(target) ? names[target] : "VIS \(target + 1)", Date())
        presetWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.presetAcc = 0
            Stage.shared.preset(String(target), blend: 1.5)
        }
        presetWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: w)
        changed()
        told(nil, source, index: 15)
    }
    func goPage(_ n: Int) {
        let count = max(1, min(VJ.livePages, pages.count))
        page = ((n % count) + count) % count
        flash = nil
        changed()
    }
    /// the stage's frame values (about 20 times a second): the preset's own motion reaches the rings and the screen
    func fromStage(_ v: [String: Double]) {
        var any = false
        for (k, x) in v where abs((live[k] ?? .nan) - x) > 1e-6 || live[k] == nil { live[k] = x; any = true }
        if any { E16Link.shared.refresh() }
    }
    private func changed() { handAt = Date(); E16Link.shared.refresh(now: true) }
    /// a change from outside this file (the API's search): the device's title and the faded controls follow
    func touch(source: String) { lastSource = source; changed() }

    static func fmt(_ v: Double, _ p: Param) -> String {
        if p.isSwitch { return v >= 0.5 ? "ON" : "OFF" }
        if p.kind == "i" { return String(Int(v.rounded())) }
        return abs(v) >= 10 ? String(format: "%.1f", v) : String(format: "%.3f", v)
    }
    /// GET /params
    func paramsJSON() -> [[String: Any]] {
        pages.map { pg in
            ["n": pg.n, "name": pg.name, "colour": pg.colour, "live": pg.n <= VJ.livePages,
             "knobs": pg.knobs.enumerated().map { i, p -> [String: Any] in
                 guard let p else { return ["knob": i + 1] }
                 return ["knob": i + 1, "id": p.key, "label": p.label, "word": p.word, "help": p.help, "needs": p.needs,
                         "kind": p.kind, "min": p.lo, "max": p.hi, "default": p.def, "what": p.what]
             }]
        }
    }
    /// GET /state
    func stateJSON() -> [String: Any] {
        let pg = current
        return ["page": page + 1, "page_name": pg?.name ?? "", "source": lastSource, "search_open": UIState.shared.search,
                "preset": ["name": preset, "index": presetIx, "count": presetCount],
                "params": (pg?.knobs ?? []).enumerated().compactMap { i, p -> [String: Any]? in
                    guard let p else { return nil }
                    return ["knob": i + 1, "id": p.key, "label": p.label, "word": p.word, "value": value(p), "on": isOn(p), "dimmed": dimmed(p),
                            "offset": p.isSwitch ? (sw[p.key].map { $0 as Any } ?? NSNull()) : (offset[p.key] ?? 0) as Any, "ring": amount(p)]
                }]
    }
}
