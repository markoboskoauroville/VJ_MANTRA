// Skins.swift: the shared SKIN kit of every Mantra audio app (MANTRA_MANIFEST modules/audio-design-language.md, "SKINS" and
// "The SKIN button", Marko 14.12.2026: "All these images pasted become options for different skins. Make in each application
// a skin button, which is going to be a dropdown menu, and I can just choose between these few looks.").
// Copied UNCHANGED into the app's sources (like kits/mac-gear). Four skins in the dropdown order COPPER (default, Marko's favourite: "the copper wins"), PLATES, FOUNDRY, HEAVEN.
// Our own drawing and names: never the makers' logos or product names.
//
// Use:
//   SkinStore.shared.skin            the Skin in force (palette, fonts, knob and meter style)
//   SkinButton()                     the SKIN dropdown for the top bar (live switch, remembered in UserDefaults "skin", default COPPER)
//   SkinKnob(frac:, size:)           a knob: dark cap + arc (COPPER, PLATES, HEAVEN) or cream cap + ring of LED dots (FOUNDRY)
//   SkinMeter(v:, width:)            a vertical meter, v = 0...1: solid bars (PLATES, COPPER) or LED dots (FOUNDRY, HEAVEN)
//   SkinBackdrop()                   the window background: gradient, glow, and the soft honeycomb on every skin (needs kits/honeycomb/Honeycomb.swift)
//   Observe SkinStore.shared in the root view and put .id(SkinStore.shared.id) on its content: the whole window restyles live.
//   NotificationCenter name .skinChanged is posted on every switch (for an NSWindow.backgroundColor and the like).
import SwiftUI
import AppKit

extension Notification.Name { static let skinChanged = Notification.Name("mantra.skinChanged") }

enum SkinID: String, CaseIterable, Identifiable {
    case copper = "COPPER", plates = "PLATES", foundry = "FOUNDRY", heaven = "HEAVEN"   // the dropdown order; COPPER is the default (Marko, 14.12.2026: "the copper wins")
    var id: String { rawValue }
}
enum SkinKnobStyle { case arc, ledRing }
enum SkinMeterStyle { case bars, dots }

fileprivate func skinHex(_ v: UInt32, _ a: Double = 1) -> Color {
    Color(red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255).opacity(a)
}

struct Skin {
    let id: SkinID
    // surfaces
    let bgTop: Color, bgBottom: Color, panelTop: Color, panelBottom: Color, well: Color, line: Color
    let ledOff: Color
    // writing
    let ink: Color, dim: Color
    // accents
    let accent: Color, accent2: Color, meterBar: Color, hot: Color, clip: Color
    // glow at the foot of a panel / window
    let glowColor: Color, glowOpacity: Double
    // knob and fader cap
    let capTop: Color, capBottom: Color, capMark: Color, capLight: Bool
    let knob: SkinKnobStyle, meter: SkinMeterStyle, pointerDot: Bool, arcWidth: CGFloat
    /// the honeycomb's hairline tone: a light tone of the BACKGROUND's hue, never the accent (kits/honeycomb, on every skin)
    let honeycombTint: Color
    // type: one scale factor (the faces differ in apparent size), the labels' and the values' design
    enum Face { case rounded, sans, sansLight, mono }       // v2 14.12.2026: no condensed face any more (titles: proportional, a little chubby)
    let labelFace: Face, valueFace: Face
    /// the strip colours (also what the E16's rings show for an app nobody coloured)
    let strips: [(Double, Double, Double)]
    /// MASTER's own colour in this skin
    let masterRGB: (Double, Double, Double)

    var bg: LinearGradient { LinearGradient(colors: [bgTop, bgBottom], startPoint: .top, endPoint: .bottom) }
    var panelFill: LinearGradient { LinearGradient(colors: [panelTop, panelBottom], startPoint: .top, endPoint: .bottom) }
    var glow: RadialGradient { RadialGradient(colors: [glowColor.opacity(glowOpacity), .clear], center: .bottom, startRadius: 0, endRadius: 120) }
    var capFill: LinearGradient { LinearGradient(colors: [capTop, capBottom], startPoint: .top, endPoint: .bottom) }
    var windowNSColor: NSColor { NSColor(bgBottom) }

    func font(_ size: CGFloat, _ face: Face) -> Font {
        switch face {
        case .rounded: return .system(size: size * 0.86, weight: .semibold, design: .rounded)
        case .sans: return .system(size: size * 0.80, weight: .semibold)
        case .sansLight: return .system(size: size * 0.78, weight: .light)
        case .mono: return .system(size: size * 0.76, weight: .bold, design: .monospaced)
        }
    }
    /// titles, labels, names, in title points (each face is scaled to match)
    func label(_ size: CGFloat) -> Font { font(size, labelFace) }
    /// numbers and readouts (HEAVEN: dot-matrix style monospaced)
    func value(_ size: CGFloat) -> Font { font(size, valueFace) }

    static let plates = Skin(   // Lustrous Plates Surround: charcoal, pink-red #f73c69, condensed capitals, pink bars
        id: .plates, bgTop: skinHex(0x1f2123), bgBottom: skinHex(0x0f1014), panelTop: skinHex(0x34353a), panelBottom: skinHex(0x26272a),
        well: skinHex(0x0d0e11), line: .white.opacity(0.08), ledOff: skinHex(0x262729),
        ink: skinHex(0xe6e6e8), dim: skinHex(0x9a9ca0),
        accent: skinHex(0xf73c69), accent2: skinHex(0xff7387), meterBar: skinHex(0xcf3960), hot: skinHex(0xff7387), clip: skinHex(0xff1f33),
        glowColor: skinHex(0xf73c69), glowOpacity: 0.20,
        capTop: skinHex(0x4a4c51), capBottom: skinHex(0x242528), capMark: .white.opacity(0.92), capLight: false,
        knob: .arc, meter: .bars, pointerDot: false, arcWidth: 2.5, honeycombTint: skinHex(0xe4e6ee),
        labelFace: .rounded, valueFace: .rounded,
        strips: [(0.969, 0.235, 0.412), (0.94, 0.45, 0.40), (0.86, 0.36, 0.52), (0.62, 0.63, 0.66), (0.80, 0.30, 0.34), (0.92, 0.60, 0.52)],
        masterRGB: (0.91, 0.91, 0.92))

    static let foundry = Skin(  // M7 Link: very dark, cream knob caps, red LED-dot rings, vivid red values, gold second accent
        id: .foundry, bgTop: skinHex(0x1d1d1f), bgBottom: skinHex(0x0a0a0b), panelTop: skinHex(0x2a2a2c), panelBottom: skinHex(0x1c1c1e),
        well: skinHex(0x080809), line: .white.opacity(0.07), ledOff: skinHex(0x3a1a1c),
        ink: skinHex(0xeeeeec), dim: skinHex(0x9b9b9d),
        accent: skinHex(0xe8222b), accent2: skinHex(0xd2ae54), meterBar: skinHex(0xd9232c), hot: skinHex(0xff5258), clip: skinHex(0xff2a2a),
        glowColor: skinHex(0xe8222b), glowOpacity: 0.06,
        capTop: skinHex(0xf3f1ec), capBottom: skinHex(0xb8b6b0), capMark: skinHex(0xe8222b), capLight: true,
        knob: .ledRing, meter: .dots, pointerDot: true, arcWidth: 2.5, honeycombTint: skinHex(0xf0eeea),
        labelFace: .rounded, valueFace: .sans,
        strips: [(0.91, 0.13, 0.17), (0.82, 0.68, 0.33), (0.93, 0.92, 0.90), (0.75, 0.20, 0.22), (0.55, 0.55, 0.57), (0.96, 0.40, 0.36)],
        masterRGB: (0.82, 0.68, 0.33))

    static let heaven = Skin(   // Seventh Heaven Professional: dark charcoal with warm red glow, dark knobs with red arc, dot-matrix red readouts
        id: .heaven, bgTop: skinHex(0x211716), bgBottom: skinHex(0x0c0707), panelTop: skinHex(0x2c1c1b), panelBottom: skinHex(0x1a1010),
        well: skinHex(0x090505), line: skinHex(0xff5a48, 0.14), ledOff: skinHex(0x3a1c1a),
        ink: skinHex(0xe9e2e0), dim: skinHex(0xb59a96),
        accent: skinHex(0xff4a3d), accent2: skinHex(0xff9a80), meterBar: skinHex(0xf04535), hot: skinHex(0xff8a70), clip: skinHex(0xff2a1f),
        glowColor: skinHex(0xff3b30), glowOpacity: 0.30,
        capTop: skinHex(0x3a3637), capBottom: skinHex(0x121011), capMark: .white.opacity(0.92), capLight: false,
        knob: .arc, meter: .dots, pointerDot: false, arcWidth: 3.2, honeycombTint: skinHex(0xf0d2cc),
        labelFace: .rounded, valueFace: .mono,
        strips: [(1.0, 0.29, 0.24), (1.0, 0.52, 0.40), (0.85, 0.22, 0.22), (0.70, 0.56, 0.54), (0.96, 0.36, 0.30), (1.0, 0.66, 0.55)],
        masterRGB: (0.91, 0.88, 0.87))

    static let copper = Skin(   // Reverb Foundry "Advanced": honeycomb charcoal, copper arcs and values (hex estimated, correct from a capture)
        id: .copper, bgTop: skinHex(0x1d1d1f), bgBottom: skinHex(0x111113), panelTop: skinHex(0x2b2b2e), panelBottom: skinHex(0x202022),
        well: skinHex(0x0c0c0e), line: .white.opacity(0.07), ledOff: skinHex(0x3a2f2a),
        ink: skinHex(0xe4e2e0), dim: skinHex(0x8f8f94),
        accent: skinHex(0xe8a07a), accent2: skinHex(0xf2c0a2), meterBar: skinHex(0xd98e68), hot: skinHex(0xffcdb0), clip: skinHex(0xff4a3a),
        glowColor: skinHex(0xe8a07a), glowOpacity: 0.09,
        capTop: skinHex(0x3b3b3f), capBottom: skinHex(0x151517), capMark: .white.opacity(0.95), capLight: false,
        knob: .arc, meter: .bars, pointerDot: true, arcWidth: 2.5, honeycombTint: skinHex(0xeee8e2),
        labelFace: .rounded, valueFace: .sansLight,
        strips: [(0.91, 0.63, 0.48), (0.80, 0.48, 0.34), (0.95, 0.76, 0.64), (0.62, 0.62, 0.65), (0.72, 0.40, 0.30), (0.86, 0.70, 0.58)],
        masterRGB: (0.89, 0.88, 0.87))

    static func of(_ id: SkinID) -> Skin {
        switch id { case .plates: return plates; case .foundry: return foundry; case .heaven: return heaven; case .copper: return copper }
    }
}

/// the skin in force; remembered per app in UserDefaults "skin"; default COPPER (nothing saved = COPPER)
final class SkinStore: ObservableObject {
    static let shared = SkinStore()
    static let key = "skin"
    @Published var id: SkinID {
        didSet {
            UserDefaults.standard.set(id.rawValue, forKey: SkinStore.key)
            NotificationCenter.default.post(name: .skinChanged, object: nil)
        }
    }
    var skin: Skin { Skin.of(id) }
    init() { id = SkinID(rawValue: UserDefaults.standard.string(forKey: SkinStore.key) ?? "") ?? .copper }
}

/// the SKIN button, a standard button placed directly next to the TOP button (Marko, 14.12.2026): a dropdown of the four looks, the one in force ticked; the choice restyles the app live
struct SkinButton: View {
    @ObservedObject var store = SkinStore.shared
    var body: some View {
        let sk = store.skin
        Menu {
            ForEach(SkinID.allCases) { s in
                Button { store.id = s } label: {
                    if s == store.id { Label(s.rawValue, systemImage: "checkmark") } else { Text(s.rawValue) }
                }
            }
        } label: {
            // the same size and style as the TOP button: 38 x 24, bold monospaced 11, grey
            Text("SKIN").font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(sk.dim)
                .frame(width: 38, height: 24).contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Skin").accessibilityIdentifier("skin")
        .help("Skin: \(store.id.rawValue). Choose COPPER, PLATES, FOUNDRY or HEAVEN")
    }
}

/// the cap of a fader: ONE line only, in the middle of the cap, in the strip's colour (Marko, 14.12.2026: "two colors in one knob
/// ... This color should be in the middle only"). No white line, no second line.
struct SkinFaderCap: View {
    let tint: Color
    @ObservedObject var store = SkinStore.shared
    var body: some View {
        let sk = store.skin
        RoundedRectangle(cornerRadius: 6).fill(sk.capFill)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.16), lineWidth: 1))
            .overlay(Capsule().fill(tint).frame(width: 20, height: 3))
            .frame(width: 30, height: 34).shadow(color: .black.opacity(0.6), radius: 3, y: 2)
    }
}

/// a knob. frac 0...1. Dark cap with a lit arc, or (FOUNDRY) a cream cap inside a ring of LED dots.
struct SkinKnob: View {
    let frac: Double
    var size: CGFloat = 30
    @ObservedObject var store = SkinStore.shared
    var body: some View {
        let sk = store.skin
        let f = max(0, min(1, frac))
        ZStack {
            if sk.knob == .ledRing {
                Canvas { ctx, sz in
                    let n = 15
                    let c = CGPoint(x: sz.width / 2, y: sz.height / 2), r = min(sz.width, sz.height) / 2 - 1.6
                    for i in 0..<n {
                        let t = Double(i) / Double(n - 1), a = (-135 + 270 * t) * Double.pi / 180
                        let p = CGPoint(x: c.x + r * CGFloat(sin(a)), y: c.y - r * CGFloat(cos(a)))
                        let d: CGFloat = 2.4
                        ctx.fill(Path(ellipseIn: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)), with: .color(t <= f + 0.0001 ? sk.accent : sk.ledOff))
                    }
                }
            } else {
                Circle().trim(from: 0.125, to: 0.875).stroke(sk.accent.opacity(sk.id == .copper ? 0.28 : 0.20), style: StrokeStyle(lineWidth: sk.arcWidth, lineCap: .round)).rotationEffect(.degrees(90))
                Circle().trim(from: 0.125, to: 0.125 + 0.75 * f).stroke(sk.accent, style: StrokeStyle(lineWidth: sk.arcWidth, lineCap: .round)).rotationEffect(.degrees(90))
            }
            Circle().fill(sk.capFill).padding(size * (sk.knob == .ledRing ? 0.20 : 0.17))
                .shadow(color: .black.opacity(0.5), radius: 1.5, y: 1)
            if sk.pointerDot {
                Circle().fill(sk.capMark).frame(width: max(2.5, size * 0.11), height: max(2.5, size * 0.11)).offset(y: -size * 0.20).rotationEffect(.degrees(-135 + 270 * f))
            } else {
                Capsule().fill(sk.capMark).frame(width: 1.5, height: size * 0.22).offset(y: -size * 0.18).rotationEffect(.degrees(-135 + 270 * f))
            }
        }.frame(width: size, height: size)
    }
}

/// a vertical meter column, v = 0...1 (0 dB at the top). Solid finely segmented bars, or round LED dots; the last bit brighter.
struct SkinMeter: View {
    let v: Float
    var width: CGFloat = 7
    @ObservedObject var store = SkinStore.shared
    var body: some View {
        let sk = store.skin
        Canvas { ctx, size in
            if sk.meter == .bars {
                let n = 60, gap: CGFloat = 0.6
                let h = (size.height - gap * CGFloat(n - 1)) / CGFloat(n)
                for i in 0..<n {
                    let frac = Float(i) / Float(n)
                    let y = size.height - CGFloat(i + 1) * h - CGFloat(i) * gap
                    let on = frac >= 0.95 ? sk.hot : sk.meterBar
                    ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: max(0.8, h))), with: .color(frac < v ? on : sk.ledOff))
                }
            } else {
                let n = 28
                let pitch = size.height / CGFloat(n)
                let d = min(size.width, pitch * 0.78)
                for i in 0..<n {
                    let frac = Float(i) / Float(n)
                    let cy = size.height - (CGFloat(i) + 0.5) * pitch
                    let on = frac >= 0.93 ? sk.hot : sk.meterBar
                    ctx.fill(Path(ellipseIn: CGRect(x: (size.width - d) / 2, y: cy - d / 2, width: d, height: d)), with: .color(frac < v ? on : sk.ledOff))
                }
            }
        }.frame(width: width)
    }
}

/// the window background: the skin's gradient, its glow, and the soft honeycomb (every skin; needs kits/honeycomb/Honeycomb.swift in the app)
struct SkinBackdrop: View {
    @ObservedObject var store = SkinStore.shared
    var body: some View {
        let sk = store.skin
        ZStack {
            Rectangle().fill(sk.bg)
            Rectangle().fill(RadialGradient(colors: [sk.glowColor.opacity(sk.glowOpacity * 0.6), .clear], center: .bottom, startRadius: 0, endRadius: 520))
            Honeycomb(tint: sk.honeycombTint, strength: 0.05)      // on every skin (Marko, 14.12.2026), kits/honeycomb
        }.ignoresSafeArea()
    }
}
