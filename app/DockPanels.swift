// DockPanels.swift (v21, item 179 steps 3-4, 21.12.2026): the top bar split into three docks (PRESETS, SOUND, SWITCHES), the
// panels that were popovers or a whole screen as docks (LAYERS, RECORDER, GANG), the preset browser (item 191, :8979) and a DEBUG
// dock; the six built-in LAYOUTS (Cmd+1..6) and his own saved layouts (save as, update, rename, delete, export, import), the
// door GET /layout, GET /layouts, POST /layout. Dock.swift keeps the tree; this file only says what goes where.
import SwiftUI
import AppKit
import WebKit
import UniformTypeIdentifiers

// MARK: - the three bars that were the top bar

/// prev, the preset menu, search, next, back / forward
struct PresetBar: View {
    var body: some View {
        FlowRow {
            Button { Act.run("preset.prev") } label: { Image(systemName: "chevron.left").frame(width: 20, height: 28) }.buttonStyle(.plain)
                .help("The visualization before")
            PresetMenu()
            Button { Act.run("search.open") } label: { Image(systemName: "magnifyingglass").frame(width: 20, height: 28) }.buttonStyle(.plain)
                .help("Search the visualizations (⌘F)")
            Button { Act.run("preset.next") } label: { Image(systemName: "chevron.right").frame(width: 20, height: 28) }.buttonStyle(.plain)
                .help("The next visualization")
            HistoryArrows()
        }
    }
}

/// a device name cut in the middle, never under 160 pt ("IN BlackHole 2ch" fits)
struct DeviceLabel: View {
    let prefix: String
    let name: String
    let symbol: String
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 11))
            Text(prefix).font(.system(size: 11, weight: .bold)).foregroundStyle(.white.opacity(0.6))
            Text(name).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
        }
        .frame(minWidth: 160, alignment: .leading)
    }
}

/// a level meter with its name (IN / OUT): no stray ticks
struct NamedMeter: View {
    let name: String
    let v: Double
    var body: some View {
        HStack(spacing: 6) {
            Text(name).font(.system(size: 11, weight: .bold)).foregroundStyle(.white.opacity(0.6))
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.12))
                    RoundedRectangle(cornerRadius: 2).fill(dockCopper).frame(width: g.size.width * CGFloat(min(1, max(0, v))))
                }
            }.frame(width: 56, height: 6)
        }
    }
}

/// the sound in and out: device menus, the input's level, the pass-through level
struct SoundBar: View {
    @ObservedObject var audio = Audio.shared
    @State private var inputs: [AudioDev] = []
    @State private var outputs: [AudioDev] = []
    @State private var apps: [(String, String)] = []
    var body: some View {
        FlowRow {
            Menu {
                Section("Input device") { ForEach(inputs) { d in Button(d.name) { audio.setSource("dev:" + d.uid) } } }
                Section("An app's own sound") { ForEach(apps, id: \.0) { a in Button(a.1) { audio.setSource("app:" + a.0) } } }
                Button("No sound in") { audio.setSource("") }
            } label: { DeviceLabel(prefix: "IN", name: audio.sourceName, symbol: "waveform") }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).frame(minWidth: 160, maxWidth: 220).fixedSize(horizontal: false, vertical: true)
            NamedMeter(name: "IN", v: Double(audio.level))
            Menu {
                ForEach(outputs) { d in Button(d.name) { audio.setOutput(d.uid) } }
                Button("No pass-through") { audio.setOutput("") }
            } label: { DeviceLabel(prefix: "OUT", name: Audio.device(audio.output, input: false)?.name ?? "none", symbol: "speaker.wave.2") }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).frame(minWidth: 160, maxWidth: 220).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Text("OUT LEVEL").font(.system(size: 11, weight: .bold)).foregroundStyle(.white.opacity(0.6))
                Slider(value: $audio.through, in: 0...1).frame(width: 72).tint(dockCopper)
            }.help("Pass-through level")
            if !audio.problem.isEmpty { Text(audio.problem).font(.system(size: 11)).foregroundStyle(Color.red).lineLimit(1) }
        }
        .onAppear(perform: reload)
        .onHover { if $0 { reload() } }
    }
    private func reload() { inputs = Audio.devices(input: true); outputs = Audio.devices(input: false); apps = Audio.soundApps() }
}

/// the switches: E16, fps, LIVE, GANG, REC, LAYERS, NOVATION, SKIN
struct SwitchBar: View {
    @ObservedObject var stage = Stage.shared
    @ObservedObject var e16 = E16Link.shared
    var body: some View {
        FlowRow {
            E16Badge(connected: e16.connected) { E16Link.shared.refresh(now: true) }
            Text(String(format: "%.0f fps", stage.fps)).font(.system(size: 11).monospacedDigit()).foregroundStyle(.white.opacity(0.6))
                .frame(width: 44)
            Button { Act.run("live") } label: { SwitchFace(text: "LIVE", on: stage.live, width: 52) }
                .buttonStyle(.plain).disabled(NSScreen.screens.count < 2 && !stage.live)
                .help(NSScreen.screens.count < 2 ? "LIVE needs a second display" : "The stage full screen on the other display")
            GangButton()
            RecButton()
            LayersButton()
            NovationButton()
            SkinButton()
        }
    }
}

/// the one SWITCH look (look pass, corrections file): on = green fill, dark text; off = white outline, white text
struct SwitchFace: View {
    let text: String
    let on: Bool
    var width: CGFloat? = nil
    var body: some View {
        Text(text).font(.system(size: 12, weight: .heavy)).lineLimit(1)
            .padding(.horizontal, width == nil ? 10 : 0)
            .frame(width: width, height: 28)
            .background(on ? dockGreen : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(on ? Color.clear : Color.white, lineWidth: 1))
            .foregroundStyle(on ? Color.black : Color.white)
            .contentShape(Rectangle())
    }
}

// MARK: - the preset browser (item 191) and the debug dock

struct BrowserDockView: NSViewRepresentable {
    static let url = URL(string: "http://127.0.0.1:8979/")!
    func makeNSView(context: Context) -> WKWebView {
        let w = WKWebView()
        w.setValue(false, forKey: "drawsBackground")
        w.load(URLRequest(url: BrowserDockView.url))
        return w
    }
    func updateNSView(_ v: WKWebView, context: Context) {}
}

/// the door, the heartbeat, the last log lines: what /debug shows, in the window
struct DebugDockView: View {
    @State private var lines: [String] = []
    @State private var beat = ""
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Door 127.0.0.1:8977/debug · build \(Debug.build)").font(.system(size: 12)).foregroundStyle(.white.opacity(0.7))
            Text(beat).font(.system(size: 12).monospacedDigit()).foregroundStyle(dockCopper)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                Text(l).font(.system(size: 11)).foregroundStyle(.white.opacity(0.8)).lineLimit(1).truncationMode(.tail)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear(perform: read)
        .onReceive(tick) { _ in read() }
    }
    private func read() {
        beat = String(format: "heartbeat %.2f s ago · %d log lines", Heart.age, DebugLog.shared.count)
        let n = DebugLog.shared.count
        lines = DebugLog.shared.since(max(0, n - 12)).lines.map { "\($0["time"] ?? "") \($0["kind"] ?? "") \($0["text"] ?? "")" }
    }
}

// MARK: - layouts

extension Dock {
    static let builtInNames = ["PERFORM", "CONTROL", "PLAY ALONG", "TWO SCREENS", "ALL FLOATING", "RECORD"]
    /// docks that start closed in a fresh layout (they open from their switch or the Docks menu)
    static let startClosed: Set<String> = ["layers", "recorder", "gang", "browser", "debug"]

    static func t(_ ids: String...) -> DockNode { .tabs(ids: ids, active: 0) }
    static func h(_ kids: [DockNode], _ s: [Double]) -> DockNode { .split(vertical: false, kids: kids, sizes: s) }
    static func v(_ kids: [DockNode], _ s: [Double]) -> DockNode { .split(vertical: true, kids: kids, sizes: s) }
    static func closing(_ root: DockNode?, floating: [String: FloatSpot] = [:]) -> DockLayout {
        let placed = Set((root?.ids ?? []) + floating.keys)
        return DockLayout(root: root, floating: floating, closed: panels.map { $0.id }.filter { !placed.contains($0) }, collapsed: [])
    }
    static let topStrip = h([t("presets"), t("sound"), t("switches")], [0.34, 0.36, 0.30])

    /// a built-in layout, made for the screens there are now
    static func builtIn(_ name: String) -> DockLayout? {
        switch name {
        case "PERFORM":
            return closing(v([t("stage"), h([t("presets"), t("transition"), t("switches")], [0.4, 0.25, 0.35])], [0.9, 0.1]))
        case "CONTROL":
            return closing(v([topStrip,
                              h([v([t("stage"), h([t("launchkey"), t("e16")], [0.64, 0.36])], [0.6, 0.4]),
                                 v([t("layers"), t("nowplaying"), t("instrument"), t("transition"), t("help")],
                                   [0.26, 0.2, 0.26, 0.12, 0.16])], [0.75, 0.25])], [0.07, 0.93]))
        case "PLAY ALONG":
            return closing(v([topStrip,
                              h([v([t("nowplaying"), t("instrument")], [0.45, 0.55]),
                                 v([h([t("stage"), v([t("transition"), t("help")], [0.5, 0.5])], [0.62, 0.38]), t("launchkey")], [0.4, 0.6])],
                                [0.28, 0.72])], [0.07, 0.93]))
        case "TWO SCREENS":
            guard NSScreen.screens.count > 1 else { return builtIn("PERFORM") }
            return closing(v([topStrip,
                              h([v([t("stage"), h([t("launchkey"), t("e16")], [0.64, 0.36])], [0.45, 0.55]),
                                 v([t("layers"), t("nowplaying"), t("instrument"), t("transition"), t("help")], [0.26, 0.2, 0.26, 0.12, 0.16])],
                                [0.7, 0.3])], [0.07, 0.93]))
        case "ALL FLOATING":
            // the stage stays in the window; every other open dock its own window, in a tidy grid on the main screen
            let ids = ["presets", "sound", "switches", "launchkey", "e16", "nowplaying", "instrument", "transition", "help"]
            let vf = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let cols = 3, rows = 3, gap: CGFloat = 8
            let cw = (vf.width - gap * CGFloat(cols + 1)) / CGFloat(cols), rh = (vf.height * 0.5 - gap * CGFloat(rows + 1)) / CGFloat(rows)
            var fl: [String: FloatSpot] = [:]
            for (i, id) in ids.enumerated() {
                let c = i % cols, r = i / cols
                let pm = panel(id)?.min ?? CGSize(width: 200, height: 80)
                let w = max(cw, pm.width), hh = max(rh, pm.height + dockTitleH)
                fl[id] = FloatSpot(x: vf.minX + gap + CGFloat(c) * (cw + gap), y: vf.minY + gap + CGFloat(rows - 1 - r) * (rh + gap),
                                   w: w, h: hh, screen: NSScreen.main?.localizedName ?? "")
            }
            return closing(t("stage"), floating: fl)
        case "RECORD":
            return closing(v([topStrip,
                              h([.tabs(ids: ["stage", "gang"], active: 0), v([t("recorder"), t("transition"), t("help")], [0.6, 0.2, 0.2])],
                                [0.68, 0.32])], [0.07, 0.93]))
        default: return nil
        }
    }

    // his own layouts: UserDefaults "dock.layouts" (name -> layout), the one in use "dock.layoutName"
    var saved: [String: DockLayout] {
        get { (UserDefaults.standard.data(forKey: "dock.layouts")).flatMap { try? JSONDecoder().decode([String: DockLayout].self, from: $0) } ?? [:] }
        set { if let d = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(d, forKey: "dock.layouts") }; objectWillChange.send() }
    }
    var layoutName: String {
        get { UserDefaults.standard.string(forKey: "dock.layoutName") ?? "CONTROL" }
        set { UserDefaults.standard.set(newValue, forKey: "dock.layoutName"); objectWillChange.send() }
    }

    /// put a layout on: floating windows closed and opened again, the Launchkey and gang switches follow
    func apply(_ l0: DockLayout, name: String) {
        let l = Dock.repaired(l0, closeNew: true)
        for id in Array(layout.floating.keys) { closeFloating(id) }
        layout = l
        syncSwitches()
        for id in l.floating.keys { reopen(id) }
        if name == "TWO SCREENS", NSScreen.screens.count > 1 { Stage.shared.setLive(true) }
        layoutName = name
        vlog("dock", "layout \(name)")
    }
    @discardableResult
    func useLayout(_ name: String) -> Bool {
        if let l = Dock.builtIn(name.uppercased()) { apply(l, name: name.uppercased()); return true }
        if let l = saved[name] { apply(l, name: name); return true }
        return false
    }
    func saveLayout(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !Dock.builtInNames.contains(n.uppercased()) else { return }
        var s = saved; s[n] = layout; saved = s; layoutName = n
    }
    func deleteLayout(_ name: String) { var s = saved; s[name] = nil; saved = s; if layoutName == name { layoutName = "CONTROL" } }
    func renameLayout(_ a: String, _ b: String) {
        let n = b.trimmingCharacters(in: .whitespaces)
        guard let l = saved[a], !n.isEmpty, !Dock.builtInNames.contains(n.uppercased()) else { return }
        var s = saved; s[a] = nil; s[n] = l; saved = s
        if layoutName == a { layoutName = n }
    }

    // the menu's dialogs
    func askName(_ title: String, _ start: String) -> String? {
        let a = NSAlert(); a.messageText = title; a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24)); f.stringValue = start; a.accessoryView = f
        a.window.initialFirstResponder = f
        return a.runModal() == .alertFirstButtonReturn ? f.stringValue : nil
    }
    func exportLayout() {
        let p = NSSavePanel(); p.allowedContentTypes = [.json]; p.nameFieldStringValue = "VJ Mantra layout \(layoutName).json"
        guard p.runModal() == .OK, let url = p.url else { return }
        let o: [String: Any] = ["name": layoutName, "layout": (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(layout))) ?? [:]]
        try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted]).write(to: url)
    }
    func importLayout() {
        let p = NSOpenPanel(); p.allowedContentTypes = [.json]
        guard p.runModal() == .OK, let url = p.url, let d = try? Data(contentsOf: url),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let lo = o["layout"],
              let ld = try? JSONSerialization.data(withJSONObject: lo), let l = try? JSONDecoder().decode(DockLayout.self, from: ld) else { return }
        var name = (o["name"] as? String) ?? url.deletingPathExtension().lastPathComponent
        if Dock.builtInNames.contains(name.uppercased()) { name += " (mine)" }
        var s = saved; s[name] = l; saved = s
        apply(l, name: name)
    }

    var layoutsJSON: [String: Any] {
        ["ok": true, "current": layoutName, "built_in": Dock.builtInNames, "saved": saved.keys.sorted()]
    }
    /// POST /layout {name} | {save: name} | {reset: true} | {delete: name} | {rename: [old, new]}
    func route(_ b: [String: Any]) -> [String: Any] {
        if b["reset"] as? Bool == true { reset() }
        if let n = b["save"] as? String { saveLayout(n) }
        if let n = b["delete"] as? String { deleteLayout(n) }
        if let r = b["rename"] as? [String], r.count == 2 { renameLayout(r[0], r[1]) }
        if let n = b["name"] as? String, !useLayout(n) { return ["ok": false, "error": "no layout '\(n)'", "layouts": layoutsJSON] }
        var j = json; j["ok"] = true; j["name"] = layoutName; return j
    }

    static let layoutActions: [Act.A] = [
        Act.A(name: "layout.use", args: "name", control: "Layout menu, Cmd+1..6") { b in
            guard let n = b["name"] as? String else { return "name?" }; return Dock.shared.useLayout(n) },
        Act.A(name: "layout.save", args: "name", control: "Layout menu: Save layout as…") { b in
            guard let n = b["name"] as? String else { return "name?" }; Dock.shared.saveLayout(n); return Dock.shared.layoutName },
        Act.A(name: "layout.delete", args: "name", control: "Layout menu: Delete") { b in
            guard let n = b["name"] as? String else { return "name?" }; Dock.shared.deleteLayout(n); return nil },
        Act.A(name: "dock.controllers", args: "on?", control: "Docks menu: Controllers together / apart") { b in
            Dock.shared.controllers(Act.flag(b["on"], !Dock.shared.controllersTogether)); return Dock.shared.controllersTogether },
        Act.A(name: "window.size", args: "w, h (points)", control: "drag the window's edge") { b in
            guard let w = Act.num(b["w"]), let h = Act.num(b["h"]), let win = Debug.mainWindow else { return "w, h?" }
            // v22: never under the window's minimum (setFrame skips it; a hand cannot go there either)
            let vf = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1440, height: 900), m = Dock.shared.minSize
            let w2 = max(w, min(vf.width - 40, max(560, m.width + 12))), h2 = max(h, min(vf.height - 40, max(380, m.height + 6 + 28)))
            var f = win.frame; let top = f.maxY
            f.size = win.frameRect(forContentRect: NSRect(x: 0, y: 0, width: w2, height: h2)).size
            f.origin.y = top - f.height
            win.setFrame(f, display: true); return ["w": win.contentLayoutRect.width, "h": win.contentLayoutRect.height] },
    ]
}

/// the Layout menu: the six built in (Cmd+1..6), his own, save / update / rename / delete / export / import
struct LayoutCommands: Commands {
    @ObservedObject var dock = Dock.shared
    var body: some Commands {
        CommandMenu("Layout") {
            ForEach(Array(Dock.builtInNames.enumerated()), id: \.offset) { i, n in
                Toggle(n.capitalized, isOn: Binding(get: { dock.layoutName == n }, set: { _ in dock.useLayout(n) }))
                    .keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: .command)
            }
            let mine = dock.saved.keys.sorted()
            if !mine.isEmpty {
                Divider()
                ForEach(mine, id: \.self) { n in
                    Toggle(n, isOn: Binding(get: { dock.layoutName == n }, set: { _ in dock.useLayout(n) }))
                }
            }
            Divider()
            Button("Save layout as…") { if let n = dock.askName("Save this layout as", "") { dock.saveLayout(n) } }
            Button("Update \(dock.layoutName)") { dock.saveLayout(dock.layoutName) }.disabled(dock.saved[dock.layoutName] == nil)
            Button("Rename \(dock.layoutName)…") { if let n = dock.askName("New name", dock.layoutName) { dock.renameLayout(dock.layoutName, n) } }
                .disabled(dock.saved[dock.layoutName] == nil)
            Button("Delete \(dock.layoutName)") { dock.deleteLayout(dock.layoutName) }.disabled(dock.saved[dock.layoutName] == nil)
            Divider()
            Button("Export layout…") { dock.exportLayout() }
            Button("Import layout…") { dock.importLayout() }
            Button("Reset built-in layouts") { dock.reset() }
        }
    }
}
