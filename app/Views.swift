// Views.swift: the window (VJ2, 19.12.2026). The stage fills the window; the controls float over it on glass panels in AAM's
// look (Skins.swift COPPER, copied UNCHANGED) and fade when the mouse rests (the brief: "transparent and glowing"). Bottom right:
// the on-screen E16, always what the device shows: the page title (the OLED), sixteen rings in the page colour (dark when off),
// each knob's label and value. Click a knob = PUSH, drag up / down = TURN (the same path as the hardware).
import SwiftUI
import AppKit

struct MainView: View {
    @ObservedObject var vj = VJ.shared
    @ObservedObject var stage = Stage.shared
    @ObservedObject var audio = Audio.shared
    @ObservedObject var e16 = E16Link.shared
    @ObservedObject var skins = SkinStore.shared
    @ObservedObject var ui = UIState.shared
    @ObservedObject var lk = Launchkey.shared
    @ObservedObject var gang = Gang.shared
    @ObservedObject var bl = Blocks.shared
    @State private var lastMove = Date()
    private let fadeTimer = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        if gang.screen { gangBody } else { stageBody }
    }
    /// v15 GANG: SOURCE | RECORD side by side under the top bar; nothing floats over the monitors
    private var gangBody: some View {
        VStack(spacing: 0) {
            TopBar().frame(height: 50).padding(10)                                   // one row high (its ideal height is taller)
            HStack(alignment: .top, spacing: 12) {
                TransitionBar()
                HelpLineView().frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 12).fixedSize(horizontal: false, vertical: true)
            if lk.showFace { HStack { LaunchkeyFace(); Spacer() }.padding(.horizontal, 12).padding(.top, 6).fixedSize(horizontal: false, vertical: true) }
            GangScreen().padding(.top, 8).frame(maxHeight: .infinity).layoutPriority(1)   // the monitors take the rest
        }
        .background(Color.black)
        .preferredColorScheme(.dark)
    }
    private var stageBody: some View {
        ZStack {
            Color.black.opacity(ui.shotClear ? 0 : 1)
            StageHost()
            if stage.live {
                VStack(spacing: 8) {
                    Text("LIVE").font(.system(size: 28, weight: .heavy)).foregroundStyle(skins.skin.accent)
                    Text("The stage is full screen on the other display.").foregroundStyle(skins.skin.dim)
                }
            }
            VStack(spacing: 0) {
                TopBar().padding(10)
                HStack(alignment: .top, spacing: 12) {
                    TransitionBar()                               // v14: always on screen (Transition.swift)
                    HelpLineView().frame(maxWidth: .infinity)     // v9: what the hardware just touched (HelpLine.swift)
                }
                .padding(.horizontal, 12)
                if lk.showFace {                                  // v11: the on-screen Launchkey at the top (LaunchkeyFace.swift)
                    HStack { LaunchkeyFace(); Spacer() }.padding(.horizontal, 12).padding(.top, 6)
                }
                if bl.shown {                                     // v17: the native panels (Blocks.swift): NOW PLAYING
                    HStack { BlockColumn(); Spacer() }.padding(.horizontal, 12).padding(.top, 6)
                }
                Spacer()
                HStack(alignment: .bottom) {
                    Spacer()
                    E16Face().padding(12)
                }
            }
            .opacity(ui.search ? 0 : (ui.faded ? 0.08 : 1))          // the search hides the floating controls (nothing shows through it)
            .animation(.easeInOut(duration: 0.6), value: ui.faded)
            if ui.search { SearchOverlay() }
        }
        .background {
            Button("") { Act.run("search.open") }.keyboardShortcut("f", modifiers: .command).hidden()
        }
        .onContinuousHover { _ in lastMove = Date(); ui.faded = false }
        .onChange(of: vj.handAt) { _, _ in lastMove = Date(); ui.faded = false }      // a turn on the E16 shows the on-screen E16
        .onChange(of: lk.lastAt) { _, _ in lastMove = Date(); ui.faded = false }      // v11: and a touch on the Launchkey
        .onChange(of: ui.wake) { _, _ in lastMove = Date(); ui.faded = false }        // v16: a window shot through the door
        .onReceive(fadeTimer) { _ in if !ui.faded, Date().timeIntervalSince(lastMove) > 4 { ui.faded = true } }
        .preferredColorScheme(.dark)
    }
}

/// glass: the skin's panel colour, half see-through, a thin light edge and the skin's glow
struct Glass: ViewModifier {
    @ObservedObject var skins = SkinStore.shared
    func body(content: Content) -> some View {
        let sk = skins.skin
        content
            .background(.ultraThinMaterial.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
            .background(sk.panelFill.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).fill(sk.glow).opacity(0.5).allowsHitTesting(false))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.10), lineWidth: 1))
    }
}
extension View { func glass() -> some View { modifier(Glass()) } }
/// VJ3 (strategy, from the proof picture): the on-screen E16 and the hover help on a near-solid dark ground (the dropdown's),
/// so labels and values read on any picture, even a bright blue one
extension View {
    func solidPanel(_ r: CGFloat = 12) -> some View {
        background(Color(red: 0.07, green: 0.07, blue: 0.08).opacity(0.88), in: RoundedRectangle(cornerRadius: r))
            .overlay(RoundedRectangle(cornerRadius: r).stroke(Color.white.opacity(0.10), lineWidth: 1))
    }
}

struct TopBar: View {
    @ObservedObject var vj = VJ.shared
    @ObservedObject var stage = Stage.shared
    @ObservedObject var audio = Audio.shared
    @ObservedObject var e16 = E16Link.shared
    @ObservedObject var skins = SkinStore.shared
    @State private var inputs: [AudioDev] = []
    @State private var outputs: [AudioDev] = []
    @State private var apps: [(String, String)] = []
    var body: some View {
        let sk = skins.skin
        HStack(spacing: 12) {
            E16Badge(connected: e16.connected) { E16Link.shared.refresh(now: true) }
            Text("VJ MANTRA").font(.system(size: 15, weight: .heavy)).tracking(1).foregroundStyle(sk.ink)
            Text("v\(VERSION)").font(.system(size: 11, weight: .semibold)).foregroundStyle(sk.dim)
            Divider().frame(height: 22)
            Button { Act.run("preset.prev") } label: { Image(systemName: "chevron.left") }.buttonStyle(.plain)
            PresetMenu()
            Button { Act.run("search.open") } label: { Image(systemName: "magnifyingglass") }.buttonStyle(.plain)
                .help("Search the visualizations (⌘F)")
            Button { Act.run("preset.next") } label: { Image(systemName: "chevron.right") }.buttonStyle(.plain)
            HistoryArrows()
            Divider().frame(height: 22)
            Menu {
                Section("Input device") {
                    ForEach(inputs) { d in Button(d.name) { audio.setSource("dev:" + d.uid) } }
                }
                Section("An app's own sound") {
                    ForEach(apps, id: \.0) { a in Button(a.1) { audio.setSource("app:" + a.0) } }
                }
                Button("No sound in") { audio.setSource("") }
            } label: { Label("IN " + audio.sourceName, systemImage: "waveform") }
                .menuStyle(.borderlessButton).frame(width: 120)
            LevelBar(v: audio.level).frame(width: 60, height: 6)
            Menu {
                ForEach(outputs) { d in Button(d.name) { audio.setOutput(d.uid) } }
                Button("No pass-through") { audio.setOutput("") }
            } label: { Label("OUT " + (Audio.device(audio.output, input: false)?.name ?? "none"), systemImage: "speaker.wave.2") }
                .menuStyle(.borderlessButton).frame(width: 120)
            Slider(value: $audio.through, in: 0...1).frame(width: 60).help("Pass-through level")
            Spacer()
            if !audio.problem.isEmpty { Text(audio.problem).font(.system(size: 11)).foregroundStyle(sk.hot).lineLimit(1) }
            Text(String(format: "%.0f fps", stage.fps)).font(.system(size: 11).monospacedDigit()).foregroundStyle(sk.dim)
            Button { Act.run("live") } label: {
                Text("LIVE").font(.system(size: 12, weight: .heavy)).frame(width: 52, height: 22)
                    .background(stage.live ? Color(red: 0.2, green: 0.82, blue: 0.48) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(stage.live ? Color.clear : Color.white, lineWidth: 1))
                    .foregroundStyle(stage.live ? Color.black : Color.white)
            }.buttonStyle(.plain).disabled(NSScreen.screens.count < 2 && !stage.live)
                .help(NSScreen.screens.count < 2 ? "LIVE needs a second display" : "The stage full screen on the other display")
            GangButton()                                              // v15 (Gang.swift)
            RecButton()                                               // VJ4 (Recorder.swift)
            LayersButton()                                            // VJ8 (Layers.swift)
            NovationButton()                                          // v11 (LaunchkeyFace.swift)
            SkinButton()
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .glass()
        .onAppear(perform: reload)
        .onHover { if $0 { reload() } }
    }
    private func reload() { inputs = Audio.devices(input: true); outputs = Audio.devices(input: false); apps = Audio.soundApps() }
}

struct LevelBar: View {
    let v: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule().fill(Color(red: 0.2, green: 0.82, blue: 0.48)).frame(width: g.size.width * max(0, min(1, v)))
            }
        }
    }
}

/// THE ON-SCREEN E16: what the device shows, drawn as the device is laid out (4 x 4, knob 1 upper left, knob 16 lower right)
struct E16Face: View {
    @ObservedObject var vj = VJ.shared
    @ObservedObject var e16 = E16Link.shared
    @ObservedObject var light = E16Light.shared
    @State private var hovered: Int?
    var body: some View {
        let look = e16.look()
        let pg = vj.current
        VStack(alignment: .leading, spacing: 8) {
            if let h = hovered { KnobHelp(index: h, param: h < 15 ? pg?.knobs[h] : nil) }
            // the OLED: the title line, white on black, as the device has it
            Text(look.title).font(.system(size: 13, weight: .bold, design: .monospaced))
                .foregroundStyle(.white).padding(.horizontal, 8).padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.black, in: RoundedRectangle(cornerRadius: 4))
            Grid(horizontalSpacing: 10, verticalSpacing: 8) {
                ForEach(0..<4, id: \.self) { row in
                    GridRow {
                        ForEach(0..<4, id: \.self) { col in
                            let i = row * 4 + col
                            KnobCell(index: i, ring: look.rings[i], label: look.labels[i],
                                     param: i < 15 ? pg?.knobs[i] : nil, colour: i == 15 ? [127, 0, 0] : (pg?.colour ?? [80, 80, 80]))
                                .onHover { inside in if inside { hovered = i } else if hovered == i { hovered = nil } }
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 360)
        .solidPanel()
    }
}

struct KnobCell: View {
    let index: Int, ring: Ring, label: String
    let param: Param?
    /// the page colour at full strength: the screen is the guide, it is not dimmed with the device's LEDs
    let colour: [Int]
    @ObservedObject var vj = VJ.shared
    @ObservedObject var mouse = KnobMouse.shared
    @State private var dragAcc: CGFloat = 0
    @State private var dragging = false
    var body: some View {
        let on = index == 15 || (param.map { vj.isOn($0) } ?? false)
        let dim = param.map { vj.dimmed($0) } ?? false             // VJ3: Echo size / Echo mirror do nothing while Echo is 0
        let hot = mouse.hovered == index                          // Marko 19:35: the knob the wheel / drag will move, clearly lit
        let m = Double(max(1, colour.max() ?? 1))                 // brightest channel to full: the hue of the page, lit
        let c = Color(red: Double(colour[0]) / m, green: Double(colour[1]) / m, blue: Double(colour[2]) / m).opacity(on || hot ? 1 : 0.35)
        VStack(spacing: 3) {
            ZStack {
                Circle().trim(from: 0.125, to: 0.875).stroke(Color.white.opacity(0.10), style: StrokeStyle(lineWidth: 5, lineCap: .round)).rotationEffect(.degrees(90))
                Circle().trim(from: 0.125, to: 0.125 + 0.75 * max(0.001, ring.amount))
                    .stroke(c, style: StrokeStyle(lineWidth: 5, lineCap: .round)).rotationEffect(.degrees(90))
                    .shadow(color: on || hot ? c.opacity(0.9) : .clear, radius: hot ? 10 : (on ? 6 : 0))
                Circle().stroke(Color.white.opacity(hot ? 0.85 : 0), lineWidth: 2).padding(1)
                Circle().fill(LinearGradient(colors: [Color(white: 0.22), Color(white: 0.08)], startPoint: .top, endPoint: .bottom)).padding(9)
                Capsule().fill(Color.white.opacity(on ? 0.9 : 0.35)).frame(width: 2, height: 9).offset(y: -9).rotationEffect(.degrees(-135 + 270 * ring.amount))
            }
            .frame(width: 50, height: 50)
            // VJ3: the plain word on screen (Marko: "what does CX mean"); the 4-letter code is the hardware OLED's only
            Text(index == 15 ? "Visualization" : (param.map { $0.word.isEmpty ? $0.label : $0.word } ?? " "))
                .font(.system(size: 10, weight: hot ? .heavy : .bold)).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(hot || on ? .white : .white.opacity(0.7))
            Text(param.map { VJ.fmt(vj.value($0), $0) } ?? (index == 15 ? "\(vj.presetIx + 1)/\(vj.presetCount)" : " "))
                .font(.system(size: 9).monospacedDigit()).foregroundStyle(Color(red: 0.85, green: 0.6, blue: 0.4)).lineLimit(1)   // copper
        }
        .opacity(dim && !hot ? 0.5 : 1)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(hot ? 0.10 : 0)))
        .help(dim ? "Needs Echo above 0 to show" : "")
        .frame(width: 72)
        .contentShape(Rectangle())
        // Marko 18:50: played like an audio plugin (Mouse.swift): double click = the preset's own value, click = PUSH, drag up /
        // down = TURN (Shift = fine; knob 16 a visualization per 28 points), the wheel over it = TURN. The hardware's own path.
        .onHover { inside in if inside { KnobMouse.shared.hovered = index } else if KnobMouse.shared.hovered == index { KnobMouse.shared.hovered = nil } }
        // ONE gesture (v3 test through the guard: with a tap gesture beside it SwiftUI took every drag for a click): under 3 points
        // of movement = a click (PUSH); the second click of a double click = back to the preset's own value; more = TURN
        .gesture(DragGesture(minimumDistance: 0).onChanged { g in
            if !dragging, abs(g.translation.height) < 3 && abs(g.translation.width) < 3 { return }
            dragging = true
            let px = KnobMouse.pxPerStep(knob: index, fine: NSEvent.modifierFlags.contains(.shift))
            let d = -g.translation.height - dragAcc
            let steps = Int(d / px)
            if steps != 0 { dragAcc += CGFloat(steps) * px; KnobMouse.turn(index, steps) }
        }.onEnded { _ in
            if !dragging {
                let n = NSApp.currentEvent?.clickCount ?? 1
                if n >= 2 { if index < 15 { KnobMouse.reset(index) } } else { KnobMouse.push(index) }
            }
            dragging = false; dragAcc = 0
        })
    }
}

/// THE SEARCH OVERLAY's one door (for the screen, the E16 and the API; VJ3's tab calls these, 19.12.2026):
///   UIState.shared.open()        show it (the filter empty, the selection on the visualization playing)
///   UIState.shared.close()       hide it, nothing loaded
///   UIState.shared.move(by: n)   the selection n places on in the list as filtered now (wraps); knob 16 turn while open
///   UIState.shared.load()        load the selected one and close; knob 16 push while open (Enter does the same)
/// State: search (open), query (the filter), selected (index into Stage.shared.names, nil = none shown), shown (the filtered list).
final class UIState: ObservableObject {
    static let shared = UIState()
    @Published var search = false
    @Published var query = ""
    @Published var selected: Int?
    /// VJ3 (Marko 19:05): All / Favourites / History (Browser.swift), the same in the search and the dropdown
    @Published var filter: BrowseFilter = .all
    /// v16 (debug layer): the recorder and layers screens open (were the buttons' own @State: now the door opens them too)
    @Published var recOpen = false
    @Published var layersOpen = false
    /// v16: a window shot is being drawn (the black under the stage see-through); wake = show the faded controls; faded = they rest
    @Published var shotClear = false
    @Published var wake = Date.distantPast
    @Published var faded = false
    var shown: [(offset: Int, element: String)] {
        let names = Library.shared.list(filter)
        let words = query.lowercased().split(separator: " ").map(String.init)
        return words.isEmpty ? names : names.filter { n in words.allSatisfy { n.element.lowercased().contains($0) } }
    }
    func open() { query = ""; selected = VJ.shared.presetIx; search = true }
    func close() { search = false }
    func move(by n: Int) {
        let list = shown
        guard !list.isEmpty else { selected = nil; return }
        let at = list.firstIndex { $0.offset == selected } ?? (n > 0 ? -1 : 0)
        selected = list[((at + n) % list.count + list.count) % list.count].offset
    }
    func load() {
        if let i = selected ?? shown.first?.offset { Stage.shared.preset(String(i)) }
        search = false
    }
    /// knob 16 (VJ3's E16Link calls these): TURN moves the selection while the overlay is open; PUSH opens it, or loads and closes
    var searchSel: Int? { selected }
    func knob16Turn(_ steps: Int) { if search { move(by: steps > 0 ? 1 : -1) } }
    func knob16Push() { if search { load() } else { open() } }
    /// the filter changed: the selection stays if it is still shown, else the first one shown
    func filtered() { if !shown.contains(where: { $0.offset == selected }) { selected = shown.first?.offset } }
}

/// THE VISUALIZATION DROPDOWN (Marko, 19.12.2026 18:25): the name opens a flat menu of every visualization, the AAM menu module
/// (Outputs.swift DefaultOutMenu: Menu, borderless, a checkmark on the one playing)
struct PresetMenu: View {
    @ObservedObject var vj = VJ.shared
    @State private var open = false
    var body: some View {
        // VJ3 (strategy, from 118's proof): the system menu was see-through (it turned green with the picture). A solid dark list
        // in a popover (the AAM menu look), one column, scrolled to the one playing when it opens.
        Button { open.toggle() } label: {
            HStack(spacing: 6) {
                Text(vj.preset.isEmpty ? "…" : vj.preset).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(.white.opacity(0.6))
            }.frame(width: 300, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(vj.preset)
        .popover(isPresented: $open, arrowEdge: .bottom) { PresetList(open: $open) }
        .help("Visualization \(vj.presetIx + 1) of \(vj.presetCount). Click: choose another. Knob 16 on the E16 steps through them.")
    }
}

/// the dropdown's list: solid dark, every visualization in one column, the one playing marked and scrolled into the middle
struct PresetList: View {
    @Binding var open: Bool
    @ObservedObject var vj = VJ.shared
    @ObservedObject var ui = UIState.shared
    @ObservedObject var lib = Library.shared
    var body: some View {
        VStack(spacing: 0) {
        FilterPicker(filter: $ui.filter).padding(8)
        ScrollViewReader { sv in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(lib.list(ui.filter), id: \.offset) { i, n in
                        let now = i == vj.presetIx
                        HStack(spacing: 0) {
                        Star(name: n).padding(.leading, 6)
                        Button { Stage.shared.preset(String(i)); open = false } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).opacity(now ? 1 : 0)
                                Text(n).font(.system(size: 12, weight: now ? .bold : .regular)).lineLimit(1).truncationMode(.middle)
                            }
                            .foregroundStyle(now ? Color(red: 1, green: 0.6, blue: 0.2) : Color.white.opacity(0.92))
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4).padding(.horizontal, 10)
                            .background(now ? Color.white.opacity(0.10) : Color.clear)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        }.id(i)
                    }
                }.padding(.vertical, 6)
            }
            .onAppear { DispatchQueue.main.async { sv.scrollTo(vj.presetIx, anchor: .center) } }
        }
        }
        .frame(width: 460, height: 580)
        .background(Color(red: 0.07, green: 0.07, blue: 0.08))
    }
}

/// THE SEARCH (Marko, 18:25): half transparent over the whole picture, every visualization in columns, the list narrows as he types;
/// click or Enter loads (Enter: the first one shown), Escape closes
struct SearchOverlay: View {
    @ObservedObject var ui = UIState.shared
    @ObservedObject var lib = Library.shared                     // a star changed: the Favourites list follows
    @ObservedObject var vj = VJ.shared
    @FocusState private var focused: Bool
    var body: some View {
        let shown = ui.shown
        ZStack {
            Color.black.opacity(0.72).ignoresSafeArea().onTapGesture { ui.close() }   // strategy: about 70 %, the names readable on a bright picture
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.7))
                    TextField("Search the visualizations", text: $ui.query)
                        .textFieldStyle(.plain).font(.system(size: 20, weight: .medium)).foregroundStyle(.white)
                        .focused($focused)
                        .onSubmit { ui.load() }
                        .onKeyPress(.escape) { ui.close(); return .handled }
                        .onKeyPress(.downArrow) { ui.move(by: 1); return .handled }
                        .onKeyPress(.upArrow) { ui.move(by: -1); return .handled }
                        .onChange(of: ui.query) { _, _ in ui.filtered() }
                    FilterPicker(filter: $ui.filter).onChange(of: ui.filter) { _, _ in ui.filtered() }
                    Text("\(shown.count) of \(Stage.shared.names.count)").font(.system(size: 12).monospacedDigit()).foregroundStyle(.white.opacity(0.6))
                    Button { ui.close() } label: { Image(systemName: "xmark") }.buttonStyle(.plain).keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                ScrollViewReader { sv in
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 8, alignment: .leading)], alignment: .leading, spacing: 4) {
                            ForEach(shown, id: \.offset) { i, n in
                                HStack(spacing: 2) {
                                Star(name: n)
                                Button { ui.selected = i; ui.load() } label: {
                                    Text(n).font(.system(size: 12, weight: i == vj.presetIx ? .bold : .regular)).lineLimit(1).truncationMode(.middle)
                                        .foregroundStyle(i == vj.presetIx ? Color(red: 1, green: 0.6, blue: 0.2) : .white.opacity(0.9))
                                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3).padding(.horizontal, 6)
                                        .background(i == ui.selected ? Color.white.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                }.id(i)
                            }
                        }
                    }
                    .onChange(of: ui.selected) { _, v in if let v { withAnimation(.easeOut(duration: 0.15)) { sv.scrollTo(v, anchor: .center) } } }
                }
            }
            .padding(40)
        }
        .onAppear { focused = true; if let v = ui.selected { DispatchQueue.main.async { ui.selected = v } } }
    }
}

/// THE HOVER HELP (Marko, 18:25: "what does CX mean ... this is very complex, I don't know what is going on"): the full name, what
/// it does to the picture in plain words, the range and the value now, and what the hand does
struct KnobHelp: View {
    let index: Int
    let param: Param?
    @ObservedObject var vj = VJ.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let p = param {
                let w = p.help.isEmpty ? KnobHelp.words[p.key] : (p.word, p.help)    // VJ3: the table's word and line (e16_pages.json "fixed")
                Text(w?.0 ?? p.label).font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                Text(w?.1 ?? p.what).font(.system(size: 12)).foregroundStyle(.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
                Text(p.isSwitch ? "Now: \(VJ.fmt(vj.value(p), p))  ·  on or off"
                     : "Now: \(VJ.fmt(vj.value(p), p))  ·  range \(VJ.fmt(p.lo, p)) to \(VJ.fmt(p.hi, p))  ·  \(vj.isOn(p) ? "your knob is ON (added to the visualization)" : "your knob is OFF (the visualization alone)")")
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(.white.opacity(0.65))
                Text(p.isSwitch ? "Click or push: switch it. Turn or wheel right: on, left: off. Double click: the visualization's own." : "Drag up / down or the wheel: change it (Shift: fine). Click or push: your change on / off. Double click: back to the visualization's own value.")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
            } else if index == 15 {
                Text("Visualization").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                Text("Turn to step to the next or previous visualization (the picture program). The name is at the top; the search (⌘F) finds one by name.")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
                Text("Now: \(vj.presetIx + 1) of \(vj.presetCount)  ·  \(vj.preset)").font(.system(size: 11)).foregroundStyle(.white.opacity(0.65)).lineLimit(2)
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .solidPanel(8)
    }
    /// full name and what it does to the picture, in plain words (page 1, MOTION)
    static let words: [String: (String, String)] = [
        "zoom": ("Zoom", "Flies into the picture (above 1) or out of it (below 1). Every frame the old picture is scaled by this, so a little goes a long way."),
        "fZoomExponent": ("Zoom curve", "How the zoom bends from the middle to the edges: above 1 the edges rush more than the centre, below 1 the centre rushes more."),
        "rot": ("Rotation", "Turns the picture a little every frame: right of 0 clockwise, left of 0 counter-clockwise. Makes it spin."),
        "warp": ("Warp amount", "How much the picture wobbles and melts like liquid. 0 = still and sharp."),
        "fWarpAnimSpeed": ("Warp speed", "How fast the liquid wobble moves."),
        "fWarpScale": ("Warp size", "The size of the wobbles: small = fine ripples, large = big slow waves."),
        "cx": ("Centre, left-right", "Where the middle of the zoom and the rotation is, across the picture: 0 = left edge, 0.5 = centre, 1 = right edge."),
        "cy": ("Centre, up-down", "Where the middle of the zoom and the rotation is, up and down: 0 = top, 0.5 = centre, 1 = bottom."),
        "dx": ("Drift left-right", "Slides the whole picture sideways a little every frame, so it streams left or right."),
        "dy": ("Drift up-down", "Slides the whole picture up or down a little every frame, so it streams like rising smoke or rain."),
        "sx": ("Stretch left-right", "Stretches (above 1) or squeezes (below 1) the picture sideways every frame."),
        "sy": ("Stretch up-down", "Stretches (above 1) or squeezes (below 1) the picture up and down every frame."),
        "fDecay": ("Trails (fade)", "How long the old pictures stay: 1 = they never fade (long glowing trails), lower = they fade quickly (clean, dark)."),
        "fGammaAdj": ("Brightness", "Brightness of the final picture: higher = brighter, washed light; lower = darker."),
        "bTexWrap": ("Wrap at the edges", "On: what leaves one edge comes back at the other (tiles). Off: the edges smear outwards."),
    ]
}

// MARK: favourites and history in the browser (VJ3, Marko 19:05; the model is Browser.swift)
/// the star on a name: click = favourite on / off (kept between starts)
struct Star: View {
    let name: String
    @ObservedObject var lib = Library.shared
    var body: some View {
        let on = lib.isFavourite(name)
        Button { lib.toggleFavourite(name) } label: {
            Image(systemName: on ? "star.fill" : "star").font(.system(size: 11))
                .foregroundStyle(on ? Color(red: 1, green: 0.78, blue: 0.2) : Color.white.opacity(0.35)).frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(on ? "Favourite: click to remove" : "Add to favourites")
    }
}
/// All / Favourites / History
struct FilterPicker: View {
    @Binding var filter: BrowseFilter
    var body: some View {
        Picker("", selection: $filter) { ForEach(BrowseFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            .pickerStyle(.segmented).labelsHidden().frame(width: 260)
    }
}
/// back / forward through the last 50 played (the history), as a browser does
struct HistoryArrows: View {
    @ObservedObject var lib = Library.shared
    var body: some View {
        HStack(spacing: 6) {
            Button { lib.walk(-1) } label: { Image(systemName: "arrow.backward") }.buttonStyle(.plain).disabled(!lib.canBack)
                .help("Back: the visualization played before")
            Button { lib.walk(1) } label: { Image(systemName: "arrow.forward") }.buttonStyle(.plain).disabled(!lib.canForward)
                .help("Forward: back to the newer one")
        }.font(.system(size: 11, weight: .semibold))
    }
}
