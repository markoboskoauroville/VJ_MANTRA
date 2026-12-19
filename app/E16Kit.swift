// E16Kit.swift: THE E16 BADGE and THE E16 OWNER, one module for every Mac app that uses the OXI E16
// (MANTRA_MANIFEST kits/e16-badge, rule modules/e16-one-owner.md). Copy this file unchanged into the app's sources; change
// it only here, then copy it again into every app that has it (README.md lists them).
//
// Marko, 14.12.2026: "Ableton Live Assistant and AAM are both using E16 ... They collide ... When I click on it, it takes
// over and then disables in all other apps ... the E16 button needs to be in all applications in the same spot ... we are
// not using the left mouse button to enable. We're using the right mouse button to open this. Change lighting, and this
// control should be universal everywhere where E16 is used ... upper left corner."
//
// THE OWNER: ~/.config/mantra-e16-owner.json {owner, pid, since} names the ONE app that holds the E16. A LEFT click on the
// badge writes it (E16Owner.claim) and posts the distributed notification "mantra.e16.changed"; every app follows within a
// second (the notification, and a 1 s look at the file as the safety net). The holder takes the E16 (Remote Mode, rings,
// labels); every other app sends nothing to it and ignores its knobs. A dead pid = nobody. Nobody named = the default
// holder, Application Audio Mixer (Mantra), as before 14.12.2026 (its safety default; no other app takes the E16 by itself).
// THE LIGHT: ~/.config/mantra-e16-light.json {brightness 0.01...1, leds_muted, screen 0|1}, the same for every app; the
// RIGHT click opens the panel from any app, holder or not, and the holder applies it.
import SwiftUI
import AppKit

enum E16Owner {
    static let file = NSHomeDirectory() + "/.config/mantra-e16-owner.json"
    static let changed = Notification.Name("mantra.e16.changed")
    /// the app that holds the E16 when nobody was chosen (its behaviour before the badge, kept until Marko says otherwise)
    static let defaultApp = "Application Audio Mixer (Mantra)"

    struct Holder: Equatable { let name: String; let pid: Int32; let since: String }

    /// the app named in the file, when its process lives
    static func named() -> Holder? {
        guard let d = FileManager.default.contents(atPath: file),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let name = j["owner"] as? String, let pid = (j["pid"] as? NSNumber)?.int32Value, pid > 0,
              kill(pid, 0) == 0 else { return nil }
        return Holder(name: name, pid: pid, since: j["since"] as? String ?? "")
    }
    /// who holds it now: the app named, else the default holder when it runs, else nobody
    static func holderName() -> String? {
        if let h = named() { return h.name }
        let runs = NSWorkspace.shared.runningApplications.contains { $0.localizedName == defaultApp }
        return runs ? defaultApp : nil
    }
    static func holds(_ app: String) -> Bool { holderName() == app }

    /// LEFT click: this app takes the E16, every other app lets go
    static func claim(_ app: String) {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let j: [String: Any] = ["owner": app, "pid": Int(getpid()), "since": f.string(from: Date())]
        try? FileManager.default.createDirectory(atPath: NSHomeDirectory() + "/.config", withIntermediateDirectories: true)
        if let d = try? JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: URL(fileURLWithPath: file), options: .atomic)
        }
        post()
    }
    /// gives the E16 back (to the default holder) when this app holds it; called at quit
    static func release(_ app: String) {
        if named()?.name == app { try? FileManager.default.removeItem(atPath: file); post() }
    }
    static func post() { DistributedNotificationCenter.default().postNotificationName(changed, object: nil, userInfo: nil, deliverImmediately: true) }
}

/// THE TAG (Marko, 14.12.2026: "on my E16, I should see who is taking the E16 ... in the first row ... at the right corner
/// what app is using, maybe an abbreviation, three letters"). The holder writes its three letters at the right end of the
/// screen's first row: the 16-character TITLE of Remote Mode's LABELS message (the only text line the protocol gives
/// besides the 16 four-letter knob labels). One tag per app, unique: add a new app here.
enum E16Tag {
    static let tags: [String: String] = [
        "Application Audio Mixer (Mantra)": "AAM",
        "Ableton Live Assistant (Mantra)": "ALA",
        "LightShow Light Playground (Mantra)": "LSP",
        "E16 Ableton Remote (Mantra)": "EAR",
        "DJ Mantra Ableton Remote for OXI E16 (Mantra)": "EAR",
        "E16 for DaVinci Resolve (Mantra)": "EDR",
        "MIDI Tools (Mantra)": "MTL",
    ]
    static func tag(_ app: String) -> String { tags[app] ?? String(E16Badge.short(app).uppercased().prefix(3)) }
    /// the 16-character title with the holder's tag in the right corner: 12 characters of the app's own title, a space, TAG
    static func title(_ text: String, app: String) -> String {
        let t = String(text.uppercased().prefix(12))
        return t + String(repeating: " ", count: 13 - t.count) + tag(app)
    }
}

/// The E16's lights, the same in every app (the file), applied by the holder.
final class E16Light: ObservableObject {
    static let shared = E16Light()
    static let file = NSHomeDirectory() + "/.config/mantra-e16-light.json"
    static let minBrightness = 0.01
    @Published private(set) var brightness = 1.0
    @Published private(set) var ledsMuted = false
    @Published private(set) var screen = 1.0
    var ledLevel: Double { ledsMuted ? 0 : brightness }
    var exists: Bool { FileManager.default.fileExists(atPath: E16Light.file) }

    init() { load() }
    func load() {
        guard let d = FileManager.default.contents(atPath: E16Light.file),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        let b = max(E16Light.minBrightness, min(1, (j["brightness"] as? NSNumber)?.doubleValue ?? 1))
        let m = (j["leds_muted"] as? Bool) ?? false
        let s = ((j["screen"] as? NSNumber)?.doubleValue ?? 1) >= 0.5 ? 1.0 : 0.0
        if b != brightness { brightness = b }
        if m != ledsMuted { ledsMuted = m }
        if s != screen { screen = s }
    }
    /// the first app with its own old settings writes them once (AAM's e16Brightness, e16LedsMuted, e16Screen)
    func seed(brightness b: Double, ledsMuted m: Bool, screen s: Double) {
        guard !exists else { return }
        brightness = max(E16Light.minBrightness, min(1, b)); ledsMuted = m; screen = s >= 0.5 ? 1 : 0; save()
    }
    func save() {
        let j: [String: Any] = ["brightness": brightness, "leds_muted": ledsMuted, "screen": screen]
        if let d = try? JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted, .sortedKeys]) {
            try? FileManager.default.createDirectory(atPath: NSHomeDirectory() + "/.config", withIntermediateDirectories: true)
            try? d.write(to: URL(fileURLWithPath: E16Light.file), options: .atomic)
        }
        E16Owner.post()
    }
    /// 1 ... 100 %; 0 means dark (the mute); moving it while muted lights the LEDs again
    func setBrightness(_ v: Double) {
        if v <= 0.001 { setLedsMuted(true); return }
        brightness = max(E16Light.minBrightness, min(1, v)); ledsMuted = false; save()
    }
    func setLedsMuted(_ m: Bool) { ledsMuted = m; save() }
    func setScreen(on: Bool) { screen = on ? 1 : 0; save() }
}

/// Who holds the E16, followed live; one per app. start(app:) once at launch.
final class E16Hub: ObservableObject {
    static let shared = E16Hub()
    private(set) var app = ""
    @Published private(set) var holder: String?            // nil = nobody
    var mine: Bool { holder == app }
    private var timer: Timer?
    func start(app: String) {
        self.app = app
        DistributedNotificationCenter.default().addObserver(forName: E16Owner.changed, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(t, forMode: .common); timer = t
        refresh()
    }
    func refresh() {
        let h = E16Owner.holderName()
        if h != holder { holder = h }
        E16Light.shared.load()
    }
    func claim() { E16Owner.claim(app); refresh() }
    func releaseAtQuit() { E16Owner.release(app) }
}

/// The colours the badge and the panel use; an app may set its own at launch (AAM: its skin).
enum E16Theme {
    static var accent: () -> Color = { Color(red: 0.97, green: 0.47, blue: 0.14) }
    static var dim: () -> Color = { Color(white: 0.45) }
    static var hot: () -> Color = { Color(red: 0.97, green: 0.24, blue: 0.24) }
    static var meter: () -> Color = { Color(red: 0.30, green: 0.80, blue: 0.45) }
    static var panelBG: () -> AnyShapeStyle = { AnyShapeStyle(Color(white: 0.10)) }
    static var ink: () -> Color = { .white }
}

/// THE BADGE, upper left in every app. Lit = held here; dim with the holder's name = held by another app; outline = nobody.
/// LEFT click: take the E16 (and `onTake`, e.g. open the app's E16 page). RIGHT click: the light panel.
struct E16Badge: View {
    @ObservedObject var hub = E16Hub.shared
    var connected = true                    // the holder found the device (false: drawn amber-dim)
    var onTake: () -> Void = {}
    /// the app's own fader for the brightness panel (AAM's), or nil for the kit's
    var fader: ((Binding<Double>) -> AnyView)? = nil
    @State private var panel = false
    static func short(_ name: String) -> String {
        let n = name.replacingOccurrences(of: " (Mantra)", with: "")
        if n == "Application Audio Mixer" { return "AAM" }
        if n == "Ableton Live Assistant" { return "LIVE" }
        let caps = n.split(separator: " ").compactMap { $0.first }.map(String.init).joined()
        return caps.count >= 2 ? caps : String(n.prefix(5))
    }
    var body: some View {
        let mine = hub.mine
        let other = hub.holder.flatMap { $0 == hub.app ? nil : $0 }
        HStack(spacing: 5) {
            Text("E16").font(.system(size: 12, weight: .heavy)).tracking(0.5).frame(width: 38, height: 20)
                .background(mine ? (connected ? E16Theme.accent() : E16Theme.dim()) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(mine ? Color.clear : E16Theme.dim(), lineWidth: 1))
                .foregroundStyle(mine ? Color.black : E16Theme.dim())
            if let other { Text(E16Badge.short(other)).font(.system(size: 9, weight: .bold)).foregroundStyle(E16Theme.dim()) }
        }
        .contentShape(Rectangle())
        .onTapGesture { if !hub.mine { hub.claim() }; onTake() }
        .overlay(RightClick { panel = true })
        .popover(isPresented: $panel, arrowEdge: .bottom) { E16LightPanel(fader: fader) }
        .help(mine ? "The E16 works here. Right click: its lights and screen."
                   : (other.map { "The E16 works in \($0). Click: take it here. Right click: its lights and screen." }
                      ?? "Nobody holds the E16. Click: take it here. Right click: its lights and screen."))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("E16")
        .accessibilityValue(mine ? "held here" : (other.map { "held by \($0)" } ?? "free"))
        .accessibilityIdentifier("e16")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default) { if !hub.mine { hub.claim() }; onTake() }
    }
}

/// THE LIGHT PANEL (AAM's E16 popup since v21, made universal 14.12.2026): the LEDs' brightness with a segment meter,
/// LEDS on / off and SCREEN on / off. The same from every app; the holder applies it to the device.
struct E16LightPanel: View {
    @ObservedObject var l = E16Light.shared
    @ObservedObject var hub = E16Hub.shared
    var fader: ((Binding<Double>) -> AnyView)? = nil
    var body: some View {
        let pct = Int((l.brightness * 100).rounded())
        let b = Binding<Double>(get: { l.brightness }, set: { l.setBrightness($0) })
        VStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: l.ledsMuted ? "lightbulb.slash" : (l.brightness < 0.35 ? "moon.fill" : "sun.max.fill")).font(.system(size: 11)).foregroundStyle(l.ledsMuted ? E16Theme.dim() : E16Theme.accent())
                Text("E16").font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 6)
                Text(hub.mine ? "here" : (hub.holder.map { E16Badge.short($0) } ?? "free")).font(.system(size: 9, weight: .medium)).foregroundStyle(hub.mine ? E16Theme.accent() : E16Theme.dim())
            }
            VStack(spacing: 6) {
                Text(l.ledsMuted ? "dark" : "\(pct) %").font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(l.ledsMuted ? E16Theme.dim() : E16Theme.accent())
                HStack(alignment: .top, spacing: 10) {
                    Group { if let fader { fader(b) } else { AnyView(E16KitFader(v: b)) } }.frame(width: 40)
                        .opacity(l.ledsMuted ? 0.45 : 1)
                    SegmentMeter(v: l.ledLevel).padding(.vertical, 12)
                }.frame(height: 200)
                HStack(spacing: 8) {
                    LightButton(name: "LEDS", lit: !l.ledsMuted,
                                help: l.ledsMuted ? "The E16's lights are off (every ring dark). Click: back to \(pct) %." : "Click: every light on the E16 off. The slider sets how bright they are.") { l.setLedsMuted(!l.ledsMuted) }
                    LightButton(name: "SCREEN", lit: l.screen >= 0.5,
                                help: l.screen >= 0.5 ? "The E16's screen shows the labels. Click: the screen blank." : "The E16's screen is blank. Click: the labels back.") { l.setScreen(on: l.screen < 0.5) }
                }
            }
        }
        .padding(14).frame(width: 200).background(E16Theme.panelBG()).foregroundStyle(E16Theme.ink()).tint(E16Theme.accent()).preferredColorScheme(.dark)
    }
}

/// the kit's own vertical fader (0.01 ... 1), for apps without one of their own
struct E16KitFader: View {
    @Binding var v: Double
    var body: some View {
        GeometryReader { g in
            let h = g.size.height, cap: CGFloat = 14
            let y = (1 - CGFloat(max(0, min(1, v)))) * (h - cap)
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 2).fill(Color.black.opacity(0.6)).frame(width: 4).frame(maxWidth: .infinity)
                RoundedRectangle(cornerRadius: 3).fill(E16Theme.accent()).frame(width: 30, height: cap).offset(y: y)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                v = max(E16Light.minBrightness, min(1, Double(1 - (d.location.y - cap / 2) / (h - cap))))
            })
        }
    }
}

/// LEDS / SCREEN: one component, lit = on, grey with "OFF" = off (AAM v27b)
struct LightButton: View {
    let name: String
    let lit: Bool
    let help: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(lit ? name : name + " OFF").font(.system(size: 10, weight: .bold)).tracking(0.5).lineLimit(1).minimumScaleFactor(0.8)
                .frame(width: 80, height: 28)
                .background(lit ? E16Theme.accent().opacity(0.9) : Color(white: 0.20), in: RoundedRectangle(cornerRadius: 4))
                .foregroundStyle(lit ? Color.white : Color(white: 0.45))
        }.buttonStyle(.plain).help(help)
    }
}

/// an old hardware meter: square LEDs in two columns, lit from the bottom; the top ones amber and red (AAM v21)
struct SegmentMeter: View {
    let v: Double
    var count = 16
    static func colour(_ i: Int, _ n: Int) -> Color {
        let f = Double(i + 1) / Double(n)
        if f > 0.875 { return E16Theme.hot() }
        if f > 0.625 { return E16Theme.accent() }
        return E16Theme.meter()
    }
    var body: some View {
        GeometryReader { g in
            let gap: CGFloat = 3
            let side = max(4, (g.size.height - 10 - gap * CGFloat(count - 1)) / CGFloat(count))
            let lit = Int((v * Double(count)).rounded(.up))
            HStack(spacing: gap) {
                ForEach(0..<2, id: \.self) { _ in
                    VStack(spacing: gap) {
                        ForEach(Array((0..<count).reversed()), id: \.self) { i in
                            Led(on: i < lit, colour: SegmentMeter.colour(i, count), side: side)
                        }
                    }
                }
            }
            .padding(5)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.black.opacity(0.55)))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.white.opacity(0.07), lineWidth: 1))
        }.frame(width: 2 * 10 + 3 + 10)
        .animation(.easeOut(duration: 0.08), value: v)
    }
}

/// Right-click (or Control-click) on the view it lies over; a plain click goes through to the control under it (AAM v22).
/// Two ways in: an event monitor, and AppKit's own hit test, which answers "here" only for a right click.
struct RightClick: NSViewRepresentable {
    let action: () -> Void
    func makeNSView(context: Context) -> RightClickView { let v = RightClickView(); v.action = action; return v }
    func updateNSView(_ v: RightClickView, context: Context) { v.action = action }
}
final class RightClickView: NSView {
    var action: (() -> Void)?
    private var monitor: Any?
    /// right clicks the monitors saw in their window, and how many opened something (by which way)
    static var seen = 0, byMonitor = 0, byHit = 0
    private static func isRight(_ e: NSEvent) -> Bool {
        e.type == .rightMouseDown || e.type == .rightMouseUp || ((e.type == .leftMouseDown || e.type == .leftMouseUp) && e.modifierFlags.contains(.control))
    }
    override func hitTest(_ p: NSPoint) -> NSView? {
        guard let e = NSApp.currentEvent, RightClickView.isRight(e), !isHiddenOrHasHiddenAncestor else { return nil }
        return frame.contains(p) ? self : nil
    }
    override func rightMouseDown(with e: NSEvent) { RightClickView.byHit += 1; action?() }
    override func mouseDown(with e: NSEvent) {
        if e.modifierFlags.contains(.control) { RightClickView.byHit += 1; action?() } else { super.mouseDown(with: e) }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] e in
            guard let self, let w = self.window, e.window === w, !self.isHiddenOrHasHiddenAncestor else { return e }
            if e.type == .leftMouseDown && !e.modifierFlags.contains(.control) { return e }
            RightClickView.seen += 1
            let p = self.convert(e.locationInWindow, from: nil)
            guard self.bounds.contains(p) else { return e }
            RightClickView.byMonitor += 1
            let a = self.action
            DispatchQueue.main.async { a?() }
            return nil
        }
    }
    deinit { if let m = monitor { NSEvent.removeMonitor(m) } }
}
/// one square LED of the meter (AAM v21)
struct Led: View {
    let on: Bool
    let colour: Color
    let side: CGFloat
    var body: some View {
        RoundedRectangle(cornerRadius: 1.5)
            .fill(on ? colour : colour.opacity(0.10))
            .overlay(RoundedRectangle(cornerRadius: 1.5).fill(LinearGradient(colors: [Color.white.opacity(on ? 0.45 : 0.06), .clear], startPoint: .top, endPoint: .center)))
            .overlay(RoundedRectangle(cornerRadius: 1.5).stroke(Color.black.opacity(0.5), lineWidth: 0.5))
            .frame(width: min(side, 10), height: side)
            .shadow(color: on ? colour.opacity(0.85) : .clear, radius: on ? 3 : 0)
    }
}
