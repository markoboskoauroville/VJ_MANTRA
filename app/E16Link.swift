// E16Link.swift: the OXI E16 as VJ Mantra's hand (VJ2, 19.12.2026), both ways. Pattern and code from Application Audio Mixer's
// E16.swift (v49); Remote Mode from the kit (E16Remote.swift, E16Kit.swift, copied UNCHANGED from MANTRA_MANIFEST kits/e16-badge).
//   hardware -> app: a turn (CC 1-16, relative) changes the value in the same call (Params.swift), the stage gets it at once,
//                    the ring goes out in the same call (E16RingSender: only the changed rings, at most 50 a second).
//   app -> hardware: a value that moves by itself (the preset, a preset change, the API) reaches the ring at most 20 times a
//                    second (the stage reports 20 times a second, the sender sends only what changed); a page change repaints
//                    the sixteen labels and rings.
// The E16 law (VJ3, E16_PAGES.md "THE LAW NOW"): knobs 1-15 = the 15 fixed knobs, turn = value, push = on/off (a switch: flips);
// knob 16 turn = visualization, push = the search (open: turn moves the selection, push loads).
// The owner rule (kit): VJ Mantra takes the E16 at start (Marko: "When it's active, it uses OXI E16"); it holds Remote Mode only
// while the owner file names it, otherwise it sends nothing at all and ignores the device. Badge click = take it back.
import Foundation
import QuartzCore
import AppKit

final class E16Link: ObservableObject {
    static let shared = E16Link()
    @Published private(set) var state = ""                // "" | "connected" | "E16 not found" | "given to X"
    private var port: E16Port?
    private var rings: E16RingSender?
    private var last: Look?
    private var screenSent: Bool?
    private var connecting = false
    private var timer: Timer?
    private var ticks = 0
    private var yieldedTo: String?
    private let sendQ = DispatchQueue(label: "vj.e16.send", qos: .userInitiated)
    var connected: Bool { port != nil }
    /// the last messages from the device (GET /e16)
    static var rawLog: [(Double, [UInt8])] = []
    static var sentLog: [(Double, String, Int)] = []
    /// ring sends that carried a change from the stage (not the hand), for the 20-a-second check
    private(set) var ringSends = 0

    func start() {
        // 20 a second: the look is built and diffed; the sender sends only the changed rings
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common); timer = t
        DistributedNotificationCenter.default().addObserver(forName: E16Owner.changed, object: nil, queue: .main) { [weak self] _ in self?.checkOwner() }
        E16Hub.shared.claim()
        checkOwner()
    }
    func stop() {
        if let p = port { p.exitRemote() }
        port = nil; rings = nil
    }

    private func mine() -> Bool { E16Owner.holds(APP_NAME) }
    private func checkOwner() {
        let other = mine() ? nil : (E16Owner.holderName() ?? "nobody")
        if other == yieldedTo, other != nil || port != nil || connecting { return }
        yieldedTo = other
        if let other {
            port?.onTimed = nil; port = nil; rings = nil; last = nil; screenSent = nil
            state = "given to " + E16Badge.short(other)
        } else { connect() }
    }
    private func connect() {
        guard port == nil, !connecting, mine() else { return }
        connecting = true
        DispatchQueue.global().async {
            let p = E16Port()
            if let p {
                p.onTimed = { [weak self] b, t in DispatchQueue.main.async { self?.heard(b, at: t) } }
                _ = p.enterRemote(timeout: 2)
            }
            DispatchQueue.main.async {
                self.connecting = false
                guard self.mine() else { return }                        // taken meanwhile: no EXIT
                self.port = p; self.last = nil; self.screenSent = nil
                self.rings = p.map { p in
                    let r = E16RingSender { [weak p] bytes in p?.send(bytes) }
                    r.onSent = { t, k in DispatchQueue.main.async { E16Link.logSent(t, "LED RING x\(k.count)", 7 * k.count + 12) } }
                    return r
                }
                self.state = p == nil ? "E16 not found" : "connected"
            }
        }
    }
    static func logSent(_ t: Double, _ what: String, _ n: Int) {
        sentTotal += 1; sentLog.append((t, what, n)); if sentLog.count > 80 { sentLog.removeFirst(sentLog.count - 80) }
    }
    private func send(_ p: E16Port, _ what: String, _ bytes: [UInt8]) {
        sendQ.async { p.send(bytes) }
        E16Link.logSent(CACurrentMediaTime(), what, bytes.count)
    }

    /// What the E16 shows now: the page's fifteen knobs in the page colour (dark when off), knob 16 red with the page number.
    func look() -> Look {
        let vj = VJ.shared
        let k = max(0, min(1, E16Light.shared.ledLevel))
        func ring(_ c: [Int], _ amount: Double) -> Ring {
            if k <= 0.001 { return Ring(r: 0, g: 0, b: 0, amount: 0) }
            return Ring(r: Int((Double(c[0]) * k).rounded()), g: Int((Double(c[1]) * k).rounded()), b: Int((Double(c[2]) * k).rounded()), amount: amount)
        }
        let pg = vj.current
        let col = pg?.colour ?? [80, 80, 80]
        let hot = KnobMouse.shared.hovered                      // the knob under the mouse: its ring at full strength (Marko 19:35)
        func hotRing(_ c: [Int], _ amount: Double) -> Ring {          // four times his LED level (never past full; LEDs off stay off)
            let h = min(1, k * 4)
            if k <= 0.001 { return Ring(r: 0, g: 0, b: 0, amount: 0) }
            return Ring(r: Int((Double(c[0]) * h).rounded()), g: Int((Double(c[1]) * h).rounded()), b: Int((Double(c[2]) * h).rounded()), amount: amount)
        }
        var labels: [String] = [], rs: [Ring] = []
        for i in 0..<15 {
            guard let p = pg?.knobs[i] else { labels.append(""); rs.append(Ring(r: 0, g: 0, b: 0, amount: 0)); continue }
            labels.append(p.label)
            if hot == i { rs.append(hotRing(col, vj.amount(p))); continue }
            rs.append(ring(vj.isOn(p) && !vj.dimmed(p) ? col : E16Link.dim(col), vj.amount(p)))   // dimmed: Echo size / mirror while Echo is 0
        }
        labels.append("VIS")                                     // knob 16: the visualization (preset), ring = where in the list
        rs.append((hot == 15 ? hotRing : ring)([127, 0, 0], vj.presetCount > 1 ? Double(vj.presetIx) / Double(vj.presetCount - 1) : 1))
        var title = pg?.name ?? ""
        if let f = vj.flash, Date().timeIntervalSince(f.1) < 1 { title = f.0 }
        if UIState.shared.search {                               // the search is open: knob 16 turns the selection, the title names it
            let n = Stage.shared.names, i = UIState.shared.selected ?? -1
            title = n.indices.contains(i) ? n[i] : "SEARCH"
        }
        return Look(name: "vj", title: E16Link.title(title), labels: labels, rings: rs)
    }
    /// off = the page colour at a tenth (the ring still says where the value is)
    static func dim(_ c: [Int]) -> [Int] { c.map { max(1, $0 / 10) } }
    /// 12 characters of the title, a space, the tag VJM (kit's E16Tag has no entry for VJ Mantra yet)
    static func title(_ t: String) -> String {
        let s = String(t.uppercased().prefix(12))
        return s + String(repeating: " ", count: 13 - s.count) + "VJM"
    }
    var shown: Look { last ?? look() }

    /// called on every change; `now` = from the hand or the API (the rings go out in this call)
    func refresh(now: Bool = false) { if now { tick(force: true) } }

    private func tick(force: Bool = false) {
        if !force { ticks += 1; if ticks % 10 == 0 { checkOwner() } }
        guard yieldedTo == nil else { return }
        if port == nil { if !force, ticks % 60 == 0 { connect() }; return }       // plugged in later: found within 3 s
        guard let port else { return }
        if !force, ticks % 60 == 0, E16Port.endpoint(destinations: true, port: 1) == nil {
            self.port = nil; rings = nil; last = nil; screenSent = nil; state = "E16 not found"; return
        }
        let l = look()
        let screenOn = E16Light.shared.screen >= 0.5
        if l == last && screenSent == screenOn { return }
        if !screenOn {
            if screenSent != false { send(port, "OLED CLEAR", E16Message.clear); screenSent = false }
        } else if screenSent != true || last == nil || l.labels != last!.labels || l.title != last!.title {
            send(port, "LABELS", E16Message.labels(title: l.title, labels: l.labels)); screenSent = true
        }
        if last == nil { rings?.reset() }
        if last?.rings != l.rings { rings?.update(l.rings); if !force { ringSends += 1 } }
        last = l
    }

    /// POST /e16 {turn|push}: the same path as the hardware (tests without a hand)
    func inject(_ b: [UInt8]) { heard(b, at: CACurrentMediaTime(), test: true) }
    /// v16 debug layer: a message from the virtual E16 (a CoreMIDI source, Debug.swift Virtual), the hardware's own path after CoreMIDI
    func virtualHeard(_ b: [UInt8]) { heard(b, at: CACurrentMediaTime(), test: true, source: "e16") }
    static var heardTotal = 0, sentTotal = 0
    private func heard(_ b: [UInt8], at t: Double, test: Bool = false, source: String? = nil) {
        E16Link.heardTotal += 1
        E16Link.rawLog.append((t, b)); if E16Link.rawLog.count > 400 { E16Link.rawLog.removeFirst(E16Link.rawLog.count - 400) }
        guard yieldedTo == nil || test, b.count >= 3 else { return }
        let kind = b[0] & 0xF0
        if kind == 0xB0, (1...16).contains(Int(b[1])) {
            VJ.shared.turn(knob: Int(b[1]) - 1, steps: E16Message.step(b[2]), source: source ?? (test ? "api-e16" : "e16"))
        } else if kind == 0x90, b[2] > 0, (0...15).contains(Int(b[1])) {
            VJ.shared.push(knob: Int(b[1]), source: source ?? (test ? "api-e16" : "e16"))
        }
    }

    var json: [String: Any] {
        let l = shown
        return ["state": state, "connected": connected, "holder": E16Owner.holderName() ?? "", "title": l.title, "labels": l.labels,
                "rings": l.rings.map { [$0.r, $0.g, $0.b, Int(($0.amount * 1000).rounded())] },
                "sent": E16Link.sentLog.suffix(20).map { ["t": $0.0, "what": $0.1, "bytes": $0.2] as [String: Any] },
                "heard": E16Link.rawLog.suffix(20).map { ["t": $0.0, "bytes": $0.1.map { String(format: "%02X", $0) }.joined(separator: " ")] as [String: Any] }]
    }
}
