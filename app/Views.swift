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
    @State private var lastMove = Date()
    @State private var faded = false
    private let fadeTimer = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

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
            VStack(spacing: 0) {
                TopBar().padding(10)
                Spacer()
                HStack(alignment: .bottom) {
                    Spacer()
                    E16Face().padding(12)
                }
            }
            .opacity(faded ? 0.08 : 1)
            .animation(.easeInOut(duration: 0.6), value: faded)
        }
        .onContinuousHover { _ in lastMove = Date(); faded = false }
        .onChange(of: vj.handAt) { _, _ in lastMove = Date(); faded = false }      // a turn on the E16 shows the on-screen E16
        .onReceive(fadeTimer) { _ in if !faded, Date().timeIntervalSince(lastMove) > 4 { faded = true } }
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
            Button { Stage.shared.preset("prev") } label: { Image(systemName: "chevron.left") }.buttonStyle(.plain)
            Text(vj.preset.isEmpty ? "…" : vj.preset).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                .frame(width: 280, alignment: .leading).foregroundStyle(sk.ink)
                .help("Preset \(vj.presetIx + 1) of \(vj.presetCount)")
            Button { Stage.shared.preset("next") } label: { Image(systemName: "chevron.right") }.buttonStyle(.plain)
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
                .menuStyle(.borderlessButton).frame(width: 190)
            LevelBar(v: audio.level).frame(width: 60, height: 6)
            Menu {
                ForEach(outputs) { d in Button(d.name) { audio.setOutput(d.uid) } }
                Button("No pass-through") { audio.setOutput("") }
            } label: { Label("OUT " + (Audio.device(audio.output, input: false)?.name ?? "none"), systemImage: "speaker.wave.2") }
                .menuStyle(.borderlessButton).frame(width: 190)
            Slider(value: $audio.through, in: 0...1).frame(width: 80).help("Pass-through level")
            Spacer()
            if !audio.problem.isEmpty { Text(audio.problem).font(.system(size: 11)).foregroundStyle(sk.hot).lineLimit(1) }
            Text(String(format: "%.0f fps", stage.fps)).font(.system(size: 11).monospacedDigit()).foregroundStyle(sk.dim)
            Button { Stage.shared.setLive(!stage.live) } label: {
                Text("LIVE").font(.system(size: 12, weight: .heavy)).frame(width: 52, height: 22)
                    .background(stage.live ? Color(red: 0.2, green: 0.82, blue: 0.48) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(stage.live ? Color.clear : Color.white, lineWidth: 1))
                    .foregroundStyle(stage.live ? Color.black : Color.white)
            }.buttonStyle(.plain).disabled(NSScreen.screens.count < 2 && !stage.live)
                .help(NSScreen.screens.count < 2 ? "LIVE needs a second display" : "The stage full screen on the other display")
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
    var body: some View {
        let look = e16.look()
        let pg = vj.current
        VStack(alignment: .leading, spacing: 8) {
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
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 360)
        .glass()
    }
}

struct KnobCell: View {
    let index: Int, ring: Ring, label: String
    let param: Param?
    /// the page colour at full strength: the screen is the guide, it is not dimmed with the device's LEDs
    let colour: [Int]
    @ObservedObject var vj = VJ.shared
    @State private var dragAcc: CGFloat = 0
    var body: some View {
        let on = index == 15 || (param.map { vj.isOn($0) } ?? false)
        let m = Double(max(1, colour.max() ?? 1))                 // brightest channel to full: the hue of the page, lit
        let c = Color(red: Double(colour[0]) / m, green: Double(colour[1]) / m, blue: Double(colour[2]) / m).opacity(on ? 1 : 0.35)
        VStack(spacing: 3) {
            ZStack {
                Circle().trim(from: 0.125, to: 0.875).stroke(Color.white.opacity(0.10), style: StrokeStyle(lineWidth: 5, lineCap: .round)).rotationEffect(.degrees(90))
                Circle().trim(from: 0.125, to: 0.125 + 0.75 * max(0.001, ring.amount))
                    .stroke(c, style: StrokeStyle(lineWidth: 5, lineCap: .round)).rotationEffect(.degrees(90))
                    .shadow(color: on ? c.opacity(0.9) : .clear, radius: on ? 6 : 0)
                Circle().fill(LinearGradient(colors: [Color(white: 0.22), Color(white: 0.08)], startPoint: .top, endPoint: .bottom)).padding(9)
                Capsule().fill(Color.white.opacity(on ? 0.9 : 0.35)).frame(width: 2, height: 9).offset(y: -9).rotationEffect(.degrees(-135 + 270 * ring.amount))
            }
            .frame(width: 50, height: 50)
            Text(label.isEmpty ? " " : label).font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(on ? .white : .white.opacity(0.45))
            Text(param.map { VJ.fmt(vj.value($0), $0) } ?? (index == 15 ? "PAGE" : " "))
                .font(.system(size: 9).monospacedDigit()).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
        }
        .frame(width: 72)
        .contentShape(Rectangle())
        .onTapGesture { E16Link.shared.inject([0x90, UInt8(index), 127]) }
        .gesture(DragGesture(minimumDistance: 3).onChanged { g in
            let d = -g.translation.height - dragAcc
            let steps = Int(d / 4)
            if steps != 0 {
                dragAcc += CGFloat(steps) * 4
                let v = UInt8(steps > 0 ? min(8, steps) : 128 + max(-8, steps))
                E16Link.shared.inject([0xB0, UInt8(index + 1), v])
            }
        }.onEnded { _ in dragAcc = 0 })
        .help(param.map { "\($0.label): \($0.what) (\($0.lo)…\($0.hi)). Click: on / off. Drag up / down: turn." } ?? (index == 15 ? "Page: click = page 1" : ""))
    }
}
