// Dock.swift: every panel a DOCK, as in OBS (v20, item 179, 21.12.2026). Marko: "make everything dockable ... put together
// automatically or be separated, same as in OBS ... It can detach, so everything is floating around."
// One module: a panel registers once (Dock.panels); the window shows a TREE of splits and tab groups (DockNode); a dock is
// dragged by its title bar onto left / right / top / bottom of any dock or of the window, or onto a dock = tabs; dividers drag
// to resize; the float key (or a drag out of the window) gives it its own window on any screen; the dock key brings it back.
// Close = the Docks menu brings it back. Lock docks: nothing moves. Nothing is ever cropped: each dock declares a minimum and
// a fit (fill / scale as one drawing / scroll). The layout is saved as JSON (UserDefaults "dock.layout").
// OBS read for behaviour only (no GPL code). The door: dock.* actions in /debug/actions, GET /debug/state "docks".
import SwiftUI
import AppKit

// MARK: - the model

/// a split (kids side by side or stacked, each with its share) or a tab group (one dock or several as tabs)
indirect enum DockNode: Codable, Equatable {
    case split(vertical: Bool, kids: [DockNode], sizes: [Double])   // vertical: kids stacked top to bottom
    case tabs(ids: [String], active: Int)

    var ids: [String] {
        switch self {
        case .tabs(let ids, _): return ids
        case .split(_, let kids, _): return kids.flatMap { $0.ids }
        }
    }
}

struct FloatSpot: Codable, Equatable {
    var x: Double; var y: Double; var w: Double; var h: Double   // screen points, AppKit (bottom-left origin)
    var screen: String
}

struct DockLayout: Codable, Equatable {
    var root: DockNode?
    var floating: [String: FloatSpot] = [:]
    var closed: [String] = []
    var collapsed: [String] = []
}

enum DockZone: String { case left, right, top, bottom, center }

/// how a dock's content meets its space: fill it, scale as one drawing (keeping proportions), or reflow + scroll
/// wrap (v22): rows reflow to the dock's width; rows: true (v28) = the dock's least height is all its rows, so none is ever hidden
enum DockFit { case fill, scale(min: CGFloat, max: CGFloat), scroll, wrap(rows: Bool) }

struct DockPanel {
    let id: String
    let title: String
    let min: CGSize
    let fit: DockFit
    let make: () -> AnyView
}

let dockCopper = Color(red: 0.85, green: 0.52, blue: 0.25)
let dockGreen = Color(red: 0x33 / 255.0, green: 0xD1 / 255.0, blue: 0x7A / 255.0)
let dockTitleH: CGFloat = 24
let dockGap: CGFloat = 6

// MARK: - the store

final class Dock: ObservableObject {
    static let shared = Dock()

    /// every dock there is (a new panel is added here, once)
    static let panels: [DockPanel] = [
        DockPanel(id: "stage", title: "STAGE", min: CGSize(width: 320, height: 180), fit: .fill) { AnyView(StageDockView()) },
        DockPanel(id: "launchkey", title: "LAUNCHKEY", min: CGSize(width: 360, height: 170), fit: .scale(min: 0.5, max: 1.6)) { AnyView(LaunchkeyFace()) },
        DockPanel(id: "e16", title: "E16", min: CGSize(width: 200, height: 220), fit: .scale(min: 0.5, max: 1.6)) { AnyView(E16Face()) },
        DockPanel(id: "nowplaying", title: "NOW PLAYING", min: CGSize(width: 340, height: 120), fit: .scroll) { AnyView(NowPlayingPanel()) },
        DockPanel(id: "instrument", title: "INSTRUMENT", min: CGSize(width: 340, height: 120), fit: .scroll) { AnyView(InstrumentPanel()) },
        DockPanel(id: "transition", title: "TRANSITION", min: CGSize(width: 260, height: 50), fit: .scale(min: 0.6, max: 1.0)) { AnyView(TransitionBar()) },
        DockPanel(id: "help", title: "HELP LINE", min: CGSize(width: 200, height: 40), fit: .wrap(rows: false)) { AnyView(HelpLineView()) },
        // v21 (step 3): the top bar as three docks, the popovers and the gang screen as docks, the preset browser, debug
        DockPanel(id: "presets", title: "PRESETS", min: CGSize(width: 300, height: 52), fit: .wrap(rows: true)) { AnyView(PresetBar()) },
        DockPanel(id: "sound", title: "SOUND", min: CGSize(width: 300, height: 52), fit: .wrap(rows: true)) { AnyView(SoundBar()) },
        DockPanel(id: "switches", title: "SWITCHES", min: CGSize(width: 300, height: 52), fit: .wrap(rows: true)) { AnyView(SwitchBar()) },
        DockPanel(id: "layers", title: "LAYERS", min: CGSize(width: 360, height: 160), fit: .scroll) { AnyView(LayersPanel()) },
        DockPanel(id: "recorder", title: "RECORDER", min: CGSize(width: 340, height: 160), fit: .scroll) { AnyView(RecorderPanel()) },
        DockPanel(id: "gang", title: "GANG", min: CGSize(width: 480, height: 350), fit: .fill) { AnyView(GangScreen()) },
        DockPanel(id: "browser", title: "PRESET BROWSER", min: CGSize(width: 320, height: 240), fit: .fill) { AnyView(BrowserDockView()) },
        DockPanel(id: "debug", title: "DEBUG", min: CGSize(width: 280, height: 120), fit: .scroll) { AnyView(DebugDockView()) },
    ]
    static func panel(_ id: String) -> DockPanel? { panels.first { $0.id == id } }

    /// the first layout: CONTROL (DockPanels.swift has the six)
    static var defaultLayout: DockLayout { builtIn("CONTROL")! }

    @Published var layout: DockLayout { didSet { save() } }
    @Published var locked: Bool { didSet { UserDefaults.standard.set(locked, forKey: "dock.locked") } }
    /// a drag in progress: the dock, and where it would land (leaf key or "@root", zone)
    @Published var dragging: String?
    @Published var hover: (key: String, zone: DockZone)?
    /// leaf key -> frame in the main window (SwiftUI global points), refreshed as they draw
    var frames: [String: CGRect] = [:]
    /// v25: panel id -> the size its content wants (scroll: its ideal size; wrap: its height at the dock's width), for the sizes check
    var content: [String: CGSize] = [:]
    /// panel id -> the least size its content needs, measured: all its wrapped rows (v28), a drawing at its smallest scale (v29).
    /// Rows follow the dock's width only, a drawing's own size follows nothing: no layout circle.
    @Published private(set) var least: [String: CGSize] = [:]
    /// v29: the room kept for a scroll bar that is always there (a mouse plugged in): the content never lies under it
    static let bar: CGFloat = 16
    func contentMeasured(_ id: String, _ s: CGSize) {
        content[id] = s
        guard let p = Dock.panel(id) else { return }
        let n: CGSize
        switch p.fit {
        case .wrap(rows: true): n = CGSize(width: 0, height: ceil(s.height))
        case .scale(let lo, _): n = CGSize(width: ceil(s.width * lo) + fitPad * 2, height: ceil(s.height * lo) + fitPad * 2)
        default: return
        }
        if abs((least[id]?.width ?? 0) - n.width) > 0.5 || abs((least[id]?.height ?? 0) - n.height) > 0.5 { least[id] = n }
    }
    var rootFrame: CGRect = .zero
    private var windows: [String: DockWindow] = [:]
    /// the tree as it was when a dock was closed: showing it again puts it back in its place if nothing else moved since
    private var closedFrom: [String: DockNode] = [:]

    init() {
        let d = UserDefaults.standard
        locked = d.bool(forKey: "dock.locked")
        if let data = d.data(forKey: "dock.layout"), let l = try? JSONDecoder().decode(DockLayout.self, from: data) {
            layout = Dock.repaired(l)
        } else {
            layout = Dock.defaultLayout
        }
    }
    private func save() {
        if let data = try? JSONEncoder().encode(layout) { UserDefaults.standard.set(data, forKey: "dock.layout") }
    }
    /// a saved layout from an older version: unknown docks out, docks added since then in at the right
    static func repaired(_ l0: DockLayout, closeNew: Bool = false) -> DockLayout {
        var l = l0
        let known = Set(panels.map { $0.id })
        for id in l.root?.ids ?? [] where !known.contains(id) { l.root = l.root.flatMap { removing(id, from: $0) } }
        l.floating = l.floating.filter { known.contains($0.key) }
        l.closed = l.closed.filter { known.contains($0) }
        let placed = Set((l.root?.ids ?? []) + Array(l.floating.keys) + l.closed)
        let bars = ["presets", "sound", "switches"]
        if !closeNew, bars.allSatisfy({ !placed.contains($0) }), let r = l.root {   // v22: a v20 layout: the top bar's docks on top
            l.root = .split(vertical: true, kids: [topStrip, r], sizes: [0.08, 0.92])
        }
        let placed2 = Set((l.root?.ids ?? []) + Array(l.floating.keys) + l.closed)
        for p in panels where !placed2.contains(p.id) {
            if closeNew || startClosed.contains(p.id) { l.closed.append(p.id) }
            else { l.root = inserting(p.id, into: l.root, target: "@root", zone: .right) }
        }
        return l
    }

    /// after the window exists: floating docks get their windows back
    func start() {
        for id in layout.floating.keys { openWindow(id) }
    }

    // MARK: tree operations (pure)

    static func key(_ ids: [String]) -> String { ids.joined(separator: "|") }

    static func removing(_ id: String, from n: DockNode) -> DockNode? {
        switch n {
        case .tabs(var ids, let a):
            guard let i = ids.firstIndex(of: id) else { return n }
            ids.remove(at: i)
            if ids.isEmpty { return nil }
            return .tabs(ids: ids, active: min(a, ids.count - 1))
        case .split(let v, let kids, let sizes):
            var k2: [DockNode] = [], s2: [Double] = []
            for (i, k) in kids.enumerated() {
                guard let r = removing(id, from: k) else { continue }
                // a split of the same direction inside: its kids join this one (no needless nesting)
                if case .split(let v2, let kk, let ss) = r, v2 == v {
                    let share = i < sizes.count ? sizes[i] : 0.1
                    k2.append(contentsOf: kk); s2.append(contentsOf: ss.map { $0 * share })
                } else {
                    k2.append(r); s2.append(i < sizes.count ? sizes[i] : 0.1)
                }
            }
            if k2.isEmpty { return nil }
            if k2.count == 1 { return k2[0] }
            return .split(vertical: v, kids: k2, sizes: normalized(s2))
        }
    }

    static func normalized(_ s: [Double]) -> [Double] {
        let t = s.reduce(0, +)
        return t > 0 ? s.map { $0 / t } : s.map { _ in 1.0 / Double(max(1, s.count)) }
    }

    static func inserting(_ id: String, into n0: DockNode?, target: String, zone: DockZone) -> DockNode {
        let new = DockNode.tabs(ids: [id], active: 0)
        guard let n = n0 else { return new }
        let vert = zone == .top || zone == .bottom
        let first = zone == .left || zone == .top
        if target == "@root" {
            if case .split(let v, var kids, var sizes) = n, v == vert {
                let share = 1.0 / Double(kids.count + 1)
                sizes = sizes.map { $0 * (1 - share) }
                if first { kids.insert(new, at: 0); sizes.insert(share, at: 0) } else { kids.append(new); sizes.append(share) }
                return .split(vertical: v, kids: kids, sizes: sizes)
            }
            return .split(vertical: vert, kids: first ? [new, n] : [n, new], sizes: first ? [0.28, 0.72] : [0.72, 0.28])
        }
        switch n {
        case .tabs(let ids, _):
            guard key(ids) == target else { return n }
            if zone == .center { return .tabs(ids: ids + [id], active: ids.count) }
            return .split(vertical: vert, kids: first ? [new, n] : [n, new], sizes: first ? [0.4, 0.6] : [0.6, 0.4])
        case .split(let v, let kids, let sizes):
            if zone != .center, vert == v {
                for (i, k) in kids.enumerated() {
                    if case .tabs(let ids, _) = k, key(ids) == target {
                        var kk = kids, ss = sizes
                        let half = ss[i] / 2
                        ss[i] = half
                        let at = first ? i : i + 1
                        kk.insert(new, at: at); ss.insert(half, at: at)
                        return .split(vertical: v, kids: kk, sizes: ss)
                    }
                }
            }
            return .split(vertical: v, kids: kids.map { inserting(id, into: $0, target: target, zone: zone) }, sizes: sizes)
        }
    }

    static func settingSizes(_ s: [Double], at path: [Int], in n: DockNode) -> DockNode {
        guard case .split(let v, let kids, let sizes) = n else { return n }
        if path.isEmpty { return .split(vertical: v, kids: kids, sizes: normalized(s)) }
        var kk = kids
        let i = path[0]
        if i < kk.count { kk[i] = settingSizes(s, at: Array(path.dropFirst()), in: kk[i]) }
        return .split(vertical: v, kids: kk, sizes: sizes)
    }

    static func settingActive(_ id: String, in n: DockNode) -> DockNode {
        switch n {
        case .tabs(let ids, let a):
            if let i = ids.firstIndex(of: id) { return .tabs(ids: ids, active: i) }
            return .tabs(ids: ids, active: a)
        case .split(let v, let kids, let sizes):
            return .split(vertical: v, kids: kids.map { settingActive(id, in: $0) }, sizes: sizes)
        }
    }

    /// the smallest size a node can have without cropping a dock
    static func minSize(_ n: DockNode, collapsed: Set<String>) -> CGSize {
        switch n {
        case .tabs(let ids, let a):
            let id = ids.indices.contains(a) ? ids[a] : ids.first ?? ""
            if collapsed.contains(id) { return CGSize(width: 160, height: dockTitleH) }
            let p = panel(id), m = p?.min ?? CGSize(width: 160, height: 80), n = shared.least[id] ?? .zero
            var w = max(m.width, n.width)
            if let p, case .scroll = p.fit { w += bar }
            return CGSize(width: w, height: max(m.height, n.height) + dockTitleH)
        case .split(let v, let kids, _):
            let ms = kids.map { minSize($0, collapsed: collapsed) }
            let gaps = CGFloat(max(0, kids.count - 1)) * dockGap
            if v { return CGSize(width: ms.map { $0.width }.max() ?? 0, height: ms.map { $0.height }.reduce(0, +) + gaps) }
            return CGSize(width: ms.map { $0.width }.reduce(0, +) + gaps, height: ms.map { $0.height }.max() ?? 0)
        }
    }
    var minSize: CGSize { layout.root.map { Dock.minSize($0, collapsed: Set(layout.collapsed)) } ?? CGSize(width: 320, height: 200) }

    // MARK: what a hand (or the door) does

    func isClosed(_ id: String) -> Bool { layout.closed.contains(id) || (id == "launchkey" && !Launchkey.shared.showFace) }
    func isFloating(_ id: String) -> Bool { layout.floating[id] != nil }

    /// take a dock out of wherever it is (tree, floating window, closed list)
    private func detach(_ id: String, _ l: inout DockLayout) {
        l.root = l.root.flatMap { Dock.removing(id, from: $0) }
        if l.floating[id] != nil { l.floating[id] = nil; closeWindow(id) }
        l.closed.removeAll { $0 == id }
    }

    @discardableResult
    func move(_ id: String, to target: String, zone: DockZone) -> Bool {
        guard Dock.panel(id) != nil, !locked else { return false }
        if target != "@root", Dock.key([id]) == target, layout.root?.ids.contains(id) == true { return false }  // onto itself
        var l = layout
        detach(id, &l)
        let t = (l.root.map { Dock.leafKeys($0) } ?? []).contains(target) ? target : "@root"
        l.root = Dock.inserting(id, into: l.root, target: t, zone: t == "@root" && zone == .center ? .right : zone)
        if id == "launchkey" { Launchkey.shared.showFace = true }
        layout = l
        vlog("dock", "\(id) -> \(zone.rawValue) of \(t)")
        return true
    }

    static func leafKeys(_ n: DockNode) -> [String] {
        switch n {
        case .tabs(let ids, _): return [key(ids)]
        case .split(_, let kids, _): return kids.flatMap { leafKeys($0) }
        }
    }

    /// its own window; at a screen point (AppKit) or where it sat last
    func float(_ id: String, at p: NSPoint? = nil, size: CGSize? = nil) {
        guard let pan = Dock.panel(id), !locked else { return }
        var l = layout
        let old = l.floating[id]
        detach(id, &l)
        let sz = size ?? CGSize(width: max(pan.min.width, 420), height: max(pan.min.height + dockTitleH, 260))
        let main = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var spot = old ?? FloatSpot(x: main.midX - sz.width / 2, y: main.midY - sz.height / 2, w: sz.width, h: sz.height, screen: NSScreen.main?.localizedName ?? "")
        if let p {                                              // the mouse holds the title bar: the window's top left under it
            spot.x = p.x - 40; spot.y = p.y - spot.h + 12
            spot.screen = (NSScreen.screens.first { $0.frame.contains(p) } ?? NSScreen.main)?.localizedName ?? ""
        }
        l.floating[id] = spot
        if id == "launchkey" { Launchkey.shared.showFace = true }
        layout = l
        openWindow(id)
        vlog("dock", "\(id) floats")
    }

    /// back into the window: where it was dropped, or at the right of the window
    func dockBack(_ id: String) { move(id, to: "@root", zone: .right) }

    func close(_ id: String) {
        guard !locked else { return }
        var l = layout
        if let r = l.root, r.ids.contains(id) { closedFrom[id] = r }
        detach(id, &l)
        l.closed.append(id)
        layout = l
        if id == "launchkey" { Launchkey.shared.showFace = false }
        if id == "gang", Gang.shared.screen { Gang.shared.screen = false }
        vlog("dock", "\(id) closed")
    }

    func show(_ id: String) {
        if id == "launchkey" { Launchkey.shared.showFace = true }
        if id == "gang" {                                       // the gang monitors show the stage too: a tab beside the stage, in front
            if !Gang.shared.screen { Gang.shared.screen = true }
            if layout.root?.ids.contains("gang") == true || isFloating("gang") { activate("gang"); return }
            var l = layout; l.closed.removeAll { $0 == "gang" }; layout = l
            let k = layout.root.map { Dock.leafKeys($0) }?.first { $0.split(separator: "|").contains("stage") } ?? "@root"
            move("gang", to: k, zone: k == "@root" ? .right : .center); return
        }
        guard isClosed(id) || (layout.root?.ids.contains(id) != true && layout.floating[id] == nil) else { return }
        var l = layout
        l.closed.removeAll { $0 == id }
        if let old = closedFrom.removeValue(forKey: id), Set(old.ids.filter { $0 != id }) == Set(l.root?.ids ?? []) { l.root = old }
        layout = l
        if layout.root?.ids.contains(id) != true { move(id, to: "@root", zone: .right) }
    }

    func toggle(_ id: String) { if isClosed(id) { show(id) } else { close(id) } }

    func collapse(_ id: String, _ v: Bool? = nil) {
        var l = layout
        let now = l.collapsed.contains(id)
        if v ?? !now { if !now { l.collapsed.append(id) } } else { l.collapsed.removeAll { $0 == id } }
        layout = l
    }

    func activate(_ id: String) { if let r = layout.root { layout.root = Dock.settingActive(id, in: r) } }

    func setSizes(_ s: [Double], at path: [Int]) {
        guard !locked, let r = layout.root else { return }
        layout.root = Dock.settingSizes(s, at: path, in: r)
    }

    /// Reset: the built-in CONTROL layout (his saved ones stay)
    func reset() { apply(Dock.defaultLayout, name: "CONTROL") }

    func closeFloating(_ id: String) { closeWindow(id) }
    func reopen(_ id: String) { openWindow(id) }
    /// the Launchkey's face and the gang screen are switches too: they follow the layout
    func syncSwitches() {
        let lk = layout.root?.ids.contains("launchkey") == true || isFloating("launchkey")
        if Launchkey.shared.showFace != lk { Launchkey.shared.showFace = lk }
        let g = layout.root?.ids.contains("gang") == true || isFloating("gang")
        if Gang.shared.screen != g { Gang.shared.screen = g }
    }

    /// CONTROLLERS: the Launchkey and the E16 side by side in one split (one click), or apart again
    var controllersTogether: Bool {
        func look(_ n: DockNode) -> Bool {
            guard case .split(let v, let kids, _) = n else { return false }
            if !v {
                for i in kids.indices.dropLast() {
                    if case .tabs(let a, _) = kids[i], case .tabs(let b, _) = kids[i + 1], a == ["launchkey"], b == ["e16"] { return true }
                }
            }
            return kids.contains { look($0) }
        }
        return layout.root.map(look) ?? false
    }
    func controllers(_ on: Bool) {
        guard !locked else { return }
        if on {
            if layout.root?.ids.contains("launchkey") != true {
                let k = layout.root.map { Dock.leafKeys($0) }?.first { $0.split(separator: "|").contains("stage") } ?? "@root"
                move("launchkey", to: k, zone: .bottom)
            }
            if let k = layout.root.map({ Dock.leafKeys($0) })?.first(where: { $0 == "launchkey" }) { move("e16", to: k, zone: .right) }
        } else if controllersTogether {
            move("e16", to: "@root", zone: .right)
        }
    }

    // MARK: the drag (DragGesture in the title bar; the mouse read in screen points, so a floating window drags back in)

    /// the mouse in the main window's SwiftUI global points, or nil when it is outside the window
    func mouseInMain() -> CGPoint? {
        guard let w = Debug.mainWindow, let cv = w.contentView, !w.isMiniaturized else { return nil }
        let sp = NSEvent.mouseLocation
        guard w.frame.contains(sp) else { return nil }
        let wp = w.convertPoint(fromScreen: sp)
        var p = cv.convert(wp, from: nil)
        if !cv.isFlipped { p.y = cv.bounds.height - p.y }
        return p
    }

    func dragMoved(_ id: String) {
        if dragging != id { dragging = id }
        guard let p = mouseInMain() else { if hover != nil { hover = nil }; return }
        let h = target(at: p, excluding: id)
        if h?.key != hover?.key || h?.zone != hover?.zone { hover = h }
    }

    func dragEnded(_ id: String) {
        let h = hover
        dragging = nil; hover = nil
        if let h { move(id, to: h.key, zone: h.zone); return }
        if mouseInMain() == nil {                               // let go outside the window: it floats there
            if isFloating(id) { return }                        // a floating one moves by its own window
            let size = frames.first { $0.key.split(separator: "|").map(String.init).contains(id) }?.value.size
            float(id, at: NSEvent.mouseLocation, size: size)
        }
    }

    /// which dock and which part of it the point is over: the window edge (24 pt), a dock's edge band, or its middle = tabs
    func target(at p: CGPoint, excluding id: String) -> (key: String, zone: DockZone)? {
        let r = rootFrame
        guard r.contains(p) else { return nil }
        let edge: CGFloat = 24
        if p.x < r.minX + edge { return ("@root", .left) }
        if p.x > r.maxX - edge { return ("@root", .right) }
        if p.y < r.minY + edge { return ("@root", .top) }
        if p.y > r.maxY - edge { return ("@root", .bottom) }
        for (k, f) in frames where f.contains(p) {
            if k == Dock.key([id]) { return nil }               // over itself alone: nothing to do
            let fx = (p.x - f.minX) / max(1, f.width), fy = (p.y - f.minY) / max(1, f.height)
            if fx > 0.3 && fx < 0.7 && fy > 0.3 && fy < 0.7 { return (k, .center) }
            let d = [(DockZone.left, fx), (.right, 1 - fx), (.top, fy), (.bottom, 1 - fy)]
            return (k, d.min { $0.1 < $1.1 }!.0)
        }
        // v21: in a gap near a dock (32 pt): it snaps to that dock's nearest side
        var best: (String, DockZone, CGFloat)?
        for (k, f) in frames where k != Dock.key([id]) {
            let dx = p.x < f.minX ? f.minX - p.x : (p.x > f.maxX ? p.x - f.maxX : 0)
            let dy = p.y < f.minY ? f.minY - p.y : (p.y > f.maxY ? p.y - f.maxY : 0)
            let d = max(dx, dy)
            guard d <= 32 else { continue }
            let z: DockZone = dx >= dy ? (p.x < f.minX ? .left : .right) : (p.y < f.minY ? .top : .bottom)
            if best == nil || d < best!.2 { best = (k, z, d) }
        }
        return best.map { ($0.0, $0.1) }
    }

    // MARK: floating windows

    private func openWindow(_ id: String) {
        guard let spot = layout.floating[id], Dock.panel(id) != nil else { return }
        if let w = windows[id] { w.orderFront(nil); return }
        var rect = NSRect(x: spot.x, y: spot.y, width: spot.w, height: spot.h)
        // a screen that is gone never loses a window: it comes back on the main screen
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(rect) }), let m = NSScreen.main?.visibleFrame {
            rect.origin = NSPoint(x: m.midX - rect.width / 2, y: m.midY - rect.height / 2)
        }
        let w = DockWindow(id: id, rect: rect)
        windows[id] = w
        w.orderFront(nil)
    }

    private func closeWindow(_ id: String) {
        guard let w = windows.removeValue(forKey: id) else { return }
        w.closingByDock = true
        w.close()
    }

    /// a floating window was moved or resized by hand
    func floatMoved(_ id: String, _ f: NSRect, _ screen: NSScreen?) {
        guard layout.floating[id] != nil else { return }
        layout.floating[id] = FloatSpot(x: f.minX, y: f.minY, w: f.width, h: f.height, screen: screen?.localizedName ?? "")
    }
    /// its red button: closed (the Docks menu brings it back)
    func floatClosedByHand(_ id: String) {
        windows[id] = nil
        guard layout.floating[id] != nil else { return }
        var l = layout
        l.floating[id] = nil
        l.closed.append(id)
        layout = l
        if id == "launchkey" { Launchkey.shared.showFace = false }
    }

    func floatWindow(_ id: String) -> NSWindow? { windows[id] }

    var json: [String: Any] {
        let data = (try? JSONEncoder().encode(layout)) ?? Data()
        let tree = (try? JSONSerialization.jsonObject(with: data)) ?? [:]
        return ["layout": tree, "name": layoutName, "controllers_together": controllersTogether, "locked": locked, "min": ["w": minSize.width, "h": minSize.height],
                "docks": Dock.panels.map { p in ["id": p.id, "title": p.title, "closed": isClosed(p.id), "floating": isFloating(p.id),
                                                 "collapsed": layout.collapsed.contains(p.id)] as [String: Any] },
                "frames": frames.filter { k, _ in (layout.root.map { Dock.leafKeys($0) } ?? []).contains(k) }.mapValues { ["x": $0.minX, "y": $0.minY, "w": $0.width, "h": $0.height] },
                "content": content.mapValues { ["w": $0.width, "h": $0.height] }]
    }

    /// the door: the same functions as the hand
    static let actions: [Act.A] = [
        Act.A(name: "dock.move", args: "id, target (a dock id or 'window'), zone left|right|top|bottom|center", control: "drag a dock by its title bar") { b in
            guard let id = b["id"] as? String else { return "id?" }
            var t = (b["target"] as? String) ?? "window"
            if t == "window" { t = "@root" } else if let k = Dock.shared.layout.root.map({ Dock.leafKeys($0) })?.first(where: { $0.split(separator: "|").map(String.init).contains(t) }) { t = k }
            return Dock.shared.move(id, to: t, zone: DockZone(rawValue: (b["zone"] as? String) ?? "right") ?? .right) },
        Act.A(name: "dock.float", args: "id, x?, y? (screen points)", control: "the float key on a dock's title bar, or drag it out of the window") { b in
            guard let id = b["id"] as? String else { return "id?" }
            if let x = Act.num(b["x"]), let y = Act.num(b["y"]) { Dock.shared.float(id, at: NSPoint(x: x, y: y)) } else { Dock.shared.float(id) }
            return nil },
        Act.A(name: "dock.dock", args: "id", control: "the dock key on a floating dock's title bar") { b in
            guard let id = b["id"] as? String else { return "id?" }; Dock.shared.dockBack(id); return nil },
        Act.A(name: "dock.close", args: "id", control: "the x on a dock's title bar") { b in
            guard let id = b["id"] as? String else { return "id?" }; Dock.shared.close(id); return nil },
        Act.A(name: "dock.show", args: "id", control: "Docks menu (checkmark)") { b in
            guard let id = b["id"] as? String else { return "id?" }; Dock.shared.show(id); return nil },
        Act.A(name: "dock.collapse", args: "id, on?", control: "the chevron on a dock's title bar") { b in
            guard let id = b["id"] as? String else { return "id?" }; Dock.shared.collapse(id, b["on"] as? Bool); return nil },
        Act.A(name: "dock.lock", args: "on?", control: "Docks menu: Lock docks (⌥⌘L)") { b in
            Dock.shared.locked = Act.flag(b["on"], Dock.shared.locked); return Dock.shared.locked },
        Act.A(name: "dock.reset", args: "", control: "Docks menu: Reset docks") { _ in Dock.shared.reset(); return nil },
        Act.A(name: "dock.sizes", args: "path [ints], sizes [numbers]", control: "drag a divider") { b in
            guard let s = b["sizes"] as? [NSNumber] else { return "sizes?" }
            Dock.shared.setSizes(s.map { $0.doubleValue }, at: (b["path"] as? [NSNumber])?.map { $0.intValue } ?? []); return nil },
    ] + Dock.layoutActions
}

// MARK: - the window's dock area

struct DockArea: View {
    @ObservedObject var dock = Dock.shared
    @ObservedObject var lk = Launchkey.shared
    @ObservedObject var gang = Gang.shared
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .topLeading) {
                if let r = dock.layout.root {
                    DockNodeView(node: r, path: [])
                } else {
                    Text("No docks. The Docks menu brings them back.").foregroundStyle(.white.opacity(0.6))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if let h = dock.hover, h.key == "@root" { DropZoneMark(zone: h.zone, edge: true) }
            }
            .onAppear { dock.rootFrame = g.frame(in: .global) }
            .onChange(of: g.frame(in: .global)) { _, f in dock.rootFrame = f }
            // the Launchkey's own x and the top bar's NOVATION switch close and open its dock (one state: showFace)
            .onChange(of: gang.screen) { _, on in
                let there = dock.layout.root?.ids.contains("gang") == true || dock.isFloating("gang")
                if !on && there { dock.close("gang") } else if on && !there { dock.show("gang") } else if on { dock.activate("gang") }
            }
            .onChange(of: lk.showFace) { _, on in
                let there = dock.layout.root?.ids.contains("launchkey") == true || dock.isFloating("launchkey")
                if !on && there { dock.close("launchkey") } else if on && !there { dock.show("launchkey") }
            }
        }
    }
}

struct DockNodeView: View {
    let node: DockNode
    let path: [Int]
    var body: some View {
        switch node {
        case .tabs(let ids, let a): AnyView(DockLeaf(ids: ids, active: a, floating: false))
        case .split(let v, let kids, let sizes): AnyView(DockSplit(vertical: v, kids: kids, sizes: sizes, path: path))
        }
    }
}

struct DockSplit: View {
    let vertical: Bool
    let kids: [DockNode]
    let sizes: [Double]
    let path: [Int]
    @ObservedObject var dock = Dock.shared
    @State private var start: [Double]?

    /// each kid's length: its share, never under its minimum (the rest give way in proportion)
    static func lengths(_ avail: CGFloat, _ sizes: [Double], _ mins: [CGFloat]) -> [CGFloat] {
        var l = sizes.map { CGFloat($0) * avail }
        for _ in 0..<4 {
            var deficit: CGFloat = 0
            for i in l.indices where l[i] < mins[i] { deficit += mins[i] - l[i]; l[i] = mins[i] }
            if deficit <= 0.5 { break }
            let room = l.indices.reduce(CGFloat(0)) { $0 + max(0, l[$1] - mins[$1]) }
            if room <= 0 { break }
            for i in l.indices where l[i] > mins[i] { l[i] -= deficit * (l[i] - mins[i]) / room }
        }
        return l
    }

    var body: some View {
        GeometryReader { g in
            let total = vertical ? g.size.height : g.size.width
            let avail = max(1, total - CGFloat(kids.count - 1) * dockGap)
            let col = Set(dock.layout.collapsed)
            let mins = kids.map { k -> CGFloat in let m = Dock.minSize(k, collapsed: col); return vertical ? m.height : m.width }
            let ls = DockSplit.lengths(avail, sizes.count == kids.count ? sizes : kids.map { _ in 1.0 / Double(kids.count) }, mins)
            let stack = ForEach(kids.indices, id: \.self) { i in
                DockNodeView(node: kids[i], path: path + [i])
                    .frame(width: vertical ? g.size.width : ls[i], height: vertical ? ls[i] : g.size.height)
                    .clipped()
                if i < kids.count - 1 { divider(i, avail: avail, mins: mins) }
            }
            if vertical { VStack(spacing: 0) { stack } } else { HStack(spacing: 0) { stack } }
        }
    }

    private func divider(_ i: Int, avail: CGFloat, mins: [CGFloat]) -> some View {
        Rectangle().fill(Color.clear)
            .frame(width: vertical ? nil : dockGap, height: vertical ? dockGap : nil)
            .overlay(Rectangle().fill(Color.white.opacity(0.08)).frame(width: vertical ? nil : 1, height: vertical ? 1 : nil))
            .contentShape(Rectangle())
            .onHover { inside in
                guard !dock.locked else { return }
                if inside { (vertical ? NSCursor.resizeUpDown : NSCursor.resizeLeftRight).push() } else { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 1).onChanged { v in
                guard !dock.locked else { return }
                let s0 = start ?? sizes
                if start == nil { start = sizes }
                let d = Double((vertical ? v.translation.height : v.translation.width) / avail)
                var s = s0
                let lo0 = Double(mins[i] / avail), lo1 = Double(mins[i + 1] / avail)
                let pair = s0[i] + s0[i + 1]
                s[i] = min(max(s0[i] + d, lo0), pair - lo1)
                s[i + 1] = pair - s[i]
                dock.setSizes(s, at: path)
            }.onEnded { _ in start = nil })
    }
}

/// one dock place: a title bar (tabs when several), its content fitted, the drop marks while a dock is dragged over it
struct DockLeaf: View {
    let ids: [String]
    let active: Int
    let floating: Bool
    @ObservedObject var dock = Dock.shared
    var body: some View {
        let id = ids.indices.contains(active) ? ids[active] : ids.first ?? ""
        let collapsed = dock.layout.collapsed.contains(id)
        let key = Dock.key(ids)
        VStack(spacing: 0) {
            DockTitleBar(ids: ids, active: id, floating: floating, collapsed: collapsed)
            if !collapsed, let p = Dock.panel(id) {
                DockContent(panel: p).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !collapsed {
                Color.clear
            }
        }
        .frame(maxHeight: collapsed ? dockTitleH : .infinity, alignment: .top)
        .background(Color(red: 0.07, green: 0.065, blue: 0.06))
        .clipShape(RoundedRectangle(cornerRadius: Style.dockRadius))
        .overlay(RoundedRectangle(cornerRadius: Style.dockRadius).stroke(Color.white.opacity(0.10), lineWidth: 1))
        .overlay { if !floating, let h = dock.hover, h.key == key { DropZoneMark(zone: h.zone, edge: false) } }
        .background(GeometryReader { g in
            Color.clear
                .onAppear { if !floating { dock.frames[key] = g.frame(in: .global) } }
                .onChange(of: g.frame(in: .global)) { _, f in if !floating { dock.frames[key] = f } }
                .onDisappear { if !floating { dock.frames[key] = nil } }
                .onChange(of: key) { old, _ in if !floating { dock.frames[old] = nil } }   // v24: no stale key after tabs change
        })
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// copper, flat: where the dragged dock lands (a band at an edge, or the whole dock = tabs)
struct DropZoneMark: View {
    let zone: DockZone
    let edge: Bool
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let f: CGFloat = edge ? 0.22 : 0.5
            let r: CGRect = {
                switch zone {
                case .left: return CGRect(x: 0, y: 0, width: w * f, height: h)
                case .right: return CGRect(x: w * (1 - f), y: 0, width: w * f, height: h)
                case .top: return CGRect(x: 0, y: 0, width: w, height: h * f)
                case .bottom: return CGRect(x: 0, y: h * (1 - f), width: w, height: h * f)
                case .center: return CGRect(x: 0, y: 0, width: w, height: h)
                }
            }()
            Rectangle().fill(dockCopper.opacity(0.28))
                .overlay(Rectangle().stroke(dockCopper, lineWidth: 2))
                .frame(width: r.width, height: r.height)
                .offset(x: r.minX, y: r.minY)
        }
        .allowsHitTesting(false)
    }
}

struct DockTitleBar: View {
    let ids: [String]
    let active: String
    let floating: Bool
    let collapsed: Bool
    @ObservedObject var dock = Dock.shared
    var body: some View {
        HStack(spacing: 8) {
            if !dock.locked {
                Image(systemName: "line.3.horizontal").font(.system(size: 10)).foregroundStyle(.white.opacity(0.45))
            }
            ForEach(ids, id: \.self) { id in
                let on = id == active
                Text(Dock.panel(id)?.title ?? id)
                    .font(Style.title).tracking(0.66).lineLimit(1)
                    .foregroundStyle(on ? Color.white : Color.white.opacity(0.5))
                    .padding(.vertical, 4)
                    .overlay(alignment: .bottom) { if ids.count > 1 && on { Rectangle().fill(dockCopper).frame(height: 2) } }
                    .contentShape(Rectangle())
                    .onTapGesture { dock.activate(id) }
                    .gesture(drag(id))
            }
            Spacer(minLength: 4)
            if !dock.locked {
                key(collapsed ? "chevron.right" : "chevron.down", collapsed ? "Open this dock" : "Fold this dock to its title") { dock.collapse(active) }
                key(floating ? "rectangle.inset.filled.and.person.filled" : "macwindow.on.rectangle",
                    floating ? "Back into the window" : "Its own window (float)") {
                    if floating { dock.dockBack(active) } else { dock.float(active) }
                }
                key("xmark", "Close (the Docks menu brings it back)") { dock.close(active) }
            } else {
                Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(.white.opacity(0.35)).help("Docks are locked (Docks menu)")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: dockTitleH)
        .background(Color(red: 0.11, green: 0.10, blue: 0.095))
        .contentShape(Rectangle())
        .gesture(drag(active))
    }
    private func drag(_ id: String) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { _ in if !dock.locked { dock.dragMoved(id) } }
            .onEnded { _ in if !dock.locked { dock.dragEnded(id) } }
    }
    private func key(_ symbol: String, _ help: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).frame(width: 20, height: 20)
        }
        .buttonStyle(.plain).foregroundStyle(.white.opacity(0.7)).help(help)
    }
}

/// v25: reports a dock content's own size to Dock.content; v28: the wrapped rows' height is published (Dock.rowsHeight)
struct ContentProbe: View {
    let id: String
    var body: some View {
        GeometryReader { g in
            Color.clear
                .onAppear { Dock.shared.contentMeasured(id, g.size) }
                .onChange(of: g.size) { _, s in Dock.shared.contentMeasured(id, s) }
        }
    }
}

/// the content in its dock: fill, scale as one drawing (proportions kept, scroll below the smallest scale), or reflow + scroll
struct DockContent: View {
    let panel: DockPanel
    var body: some View {
        switch panel.fit {
        case .fill:
            panel.make()
        case .scale(let lo, let hi):
            FitScale(id: panel.id, lo: lo, hi: hi) { panel.make() }
        case .wrap:                                   // rows or not: the same drawing, only the least height differs
            GeometryReader { g in
                // the width is fixed and the scroll bar never takes width: a bar that came and went re-wrapped the rows
                // forever (v22 hung the main thread). Rows reflow; the rest scrolls by wheel.
                ScrollView(.vertical) {
                    panel.make().padding(Style.pad).frame(width: max(1, floor(g.size.width)), alignment: .topLeading)
                        .background(ContentProbe(id: panel.id))
                }
                .scrollIndicators(.never)
            }
        case .scroll:
            GeometryReader { g in
                // v29: down only, a fixed width beside the scroll bar's own room (it covered PANIC and the LAYERS x); a dock is
                // never narrower than its content (minSize), so nothing is left to scroll sideways
                ScrollView(.vertical) {
                    panel.make().padding(Style.pad).background(ContentProbe(id: panel.id))
                        .frame(width: max(1, floor(g.size.width - Dock.bar)), alignment: .topLeading)
                        .frame(width: max(1, floor(g.size.width)), alignment: .topLeading)
                }
            }
            .scrollIndicators(.automatic)
        }
    }
}

private struct IdealSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { let n = nextValue(); if n != .zero { value = n } }
}

/// the room around a scaled drawing
let fitPad: CGFloat = 8

struct FitScale<C: View>: View {
    let id: String
    let lo: CGFloat
    let hi: CGFloat
    @ViewBuilder let content: () -> C
    @State private var ideal: CGSize = .zero
    var body: some View {
        GeometryReader { g in
            let pad = fitPad
            let w = max(1, g.size.width - pad * 2), h = max(1, g.size.height - pad * 2)
            let fit = ideal.width > 0 && ideal.height > 0 ? min(hi, w / ideal.width, h / ideal.height) : 1
            let s = max(fit, lo)
            ScrollView([.horizontal, .vertical]) {
                content()
                    .fixedSize()
                    .background(GeometryReader { p in Color.clear.preference(key: IdealSizeKey.self, value: p.size) })
                    .scaleEffect(s, anchor: .topLeading)
                    .frame(width: max(1, ideal.width * s), height: max(1, ideal.height * s), alignment: .topLeading)
                    .padding(pad)
                    .frame(minWidth: g.size.width, minHeight: g.size.height)
            }
            .scrollDisabled(fit >= lo)
            .scrollIndicators(fit >= lo ? .hidden : .automatic)
        }
        .onPreferenceChange(IdealSizeKey.self) { ideal = $0; Dock.shared.contentMeasured(id, $0) }
    }
}

/// the stage as a dock (the shared web view moves into whichever dock or window shows it)
struct StageDockView: View {
    @ObservedObject var stage = Stage.shared
    @ObservedObject var skins = SkinStore.shared
    var body: some View {
        ZStack {
            Color.black
            StageHost()
            if stage.live {
                VStack(spacing: 8) {
                    Text("LIVE").font(.system(size: 28, weight: .heavy)).foregroundStyle(skins.skin.accent)
                    Text("The stage is full screen on the other display.").foregroundStyle(skins.skin.dim)
                }
            }
        }
    }
}

// MARK: - a floating dock's window

final class DockWindow: NSPanel, NSWindowDelegate {
    let dockID: String
    var closingByDock = false
    init(id: String, rect: NSRect) {
        dockID = id
        super.init(contentRect: rect, styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        title = Dock.panel(id)?.title.capitalized ?? id
        isReleasedWhenClosed = false
        hidesOnDeactivate = false                       // keeps working when the app is in the back or the main window minimized
        isFloatingPanel = false
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.managed, .participatesInCycle, .fullScreenAuxiliary]
        appearance = NSAppearance(named: .darkAqua)
        if let p = Dock.panel(id) { contentMinSize = NSSize(width: p.min.width, height: p.min.height + dockTitleH) }
        contentView = NSHostingView(rootView: DockLeaf(ids: [id], active: 0, floating: true).padding(4)
            .background(Color.black).environment(\.colorScheme, .dark))
        delegate = self
    }
    func windowDidMove(_ n: Notification) { Dock.shared.floatMoved(dockID, frame, screen) }
    func windowDidResize(_ n: Notification) { Dock.shared.floatMoved(dockID, frame, screen) }
    func windowWillClose(_ n: Notification) { if !closingByDock { Dock.shared.floatClosedByHand(dockID) } }
}

// MARK: - the Docks menu (a checkmark list as in OBS)

struct DockCommands: Commands {
    @ObservedObject var dock = Dock.shared
    @ObservedObject var lk = Launchkey.shared
    var body: some Commands {
        CommandMenu("Docks") {
            ForEach(Dock.panels, id: \.id) { p in
                Toggle(p.title.capitalized, isOn: Binding(get: { !dock.isClosed(p.id) }, set: { _ in dock.toggle(p.id) }))
            }
            Divider()
            Toggle("Controllers together", isOn: Binding(get: { dock.controllersTogether }, set: { dock.controllers($0) }))
                .keyboardShortcut("k", modifiers: [.command, .option])
            Divider()
            Toggle("Lock docks", isOn: $dock.locked).keyboardShortcut("l", modifiers: [.command, .option])
            Button("Reset docks") { dock.reset() }
        }
    }
}
