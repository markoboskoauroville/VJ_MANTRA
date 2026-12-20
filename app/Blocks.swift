// Blocks.swift: native panels (v17). Strategy tab 20.12.2026: the shared panel module is a WEB module (panels.js); VJ Mantra is
// native, so its new controls are native blocks with the same behaviour: drag a block by its title bar to move it up / down, the
// chevron folds it, the order and the folds are remembered. One file: NOW PLAYING here; INSTRUMENT joins in its own file (v18).
import SwiftUI

private let bGreen = Color(red: 0x33 / 255.0, green: 0xD1 / 255.0, blue: 0x7A / 255.0)
private let bCopper = Color(red: 0.85, green: 0.52, blue: 0.25)

final class Blocks: ObservableObject {
    static let shared = Blocks()
    struct B { let id: String; let title: String; let make: () -> AnyView }
    /// every block there is (a new one is added here); the column shows them in `order`
    static var all: [B] = [
        B(id: "nowplaying", title: "NOW PLAYING") { AnyView(NowPlayingPanel()) },
        B(id: "instrument", title: "INSTRUMENT") { AnyView(InstrumentPanel()) },
    ]
    @Published var order: [String] { didSet { UserDefaults.standard.set(order, forKey: "blocks.order") } }
    @Published var folded: Set<String> { didSet { UserDefaults.standard.set(Array(folded), forKey: "blocks.folded") } }
    @Published var shown: Bool { didSet { UserDefaults.standard.set(shown, forKey: "blocks.shown") } }
    init() {
        let d = UserDefaults.standard
        order = d.stringArray(forKey: "blocks.order") ?? []
        folded = Set(d.stringArray(forKey: "blocks.folded") ?? [])
        shown = d.object(forKey: "blocks.shown") as? Bool ?? true
    }
    /// the saved order, with blocks added since then at the end
    var ids: [String] {
        let known = Blocks.all.map { $0.id }
        return order.filter { known.contains($0) } + known.filter { !order.contains($0) }
    }
    func move(_ id: String, before target: String) {
        var o = ids
        guard id != target, let from = o.firstIndex(of: id) else { return }
        o.remove(at: from)
        o.insert(id, at: o.firstIndex(of: target) ?? o.count)
        order = o
    }
    func fold(_ id: String, _ v: Bool? = nil) { let f = v ?? !folded.contains(id); if f { folded.insert(id) } else { folded.remove(id) } }
    var json: [String: Any] { ["order": ids, "folded": Array(folded), "shown": shown] }
}

/// the column of blocks (left side of the stage)
struct BlockColumn: View {
    @ObservedObject var bl = Blocks.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(bl.ids, id: \.self) { id in
                if let b = Blocks.all.first(where: { $0.id == id }) { BlockFrame(b: b) }
            }
        }
        .frame(width: 330)
    }
}

struct BlockFrame: View {
    let b: Blocks.B
    @ObservedObject var bl = Blocks.shared
    @State private var over = false
    var body: some View {
        let isFolded = bl.folded.contains(b.id)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal").font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
                Text(b.title).font(.system(size: 11, weight: .heavy)).tracking(0.8).foregroundStyle(.white.opacity(0.85))
                Spacer()
                Button { bl.fold(b.id) } label: {
                    Image(systemName: isFolded ? "chevron.right" : "chevron.down").font(.system(size: 10, weight: .bold)).frame(width: 18, height: 18)
                }
                .buttonStyle(.plain).foregroundStyle(.white.opacity(0.7))
                .help(isFolded ? "Open this panel" : "Fold this panel")
            }
            .padding(.horizontal, 10).frame(height: 26)
            .contentShape(Rectangle())
            .draggable(b.id)                                           // drag by the title bar
            .dropDestination(for: String.self) { items, _ in
                if let id = items.first { bl.move(id, before: b.id) }; return true
            } isTargeted: { over = $0 }
            .overlay(alignment: .top) { Rectangle().fill(over ? bCopper : .clear).frame(height: 2) }
            if !isFolded { b.make().padding(.horizontal, 10).padding(.bottom, 10) }
        }
        .solidPanel(8)
    }
}

/// NOW PLAYING: the note or chord of what plays, big; its confidence as a thin bar; bass, key, cents
struct NowPlayingPanel: View {
    @ObservedObject var ear = Ear.shared
    var body: some View {
        let n = ear.now
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(n.chord.isEmpty ? "–" : n.chord)
                    .font(.system(size: 44, weight: .bold)).foregroundStyle(n.chord.isEmpty ? Color.white.opacity(0.3) : bGreen)
                    .lineLimit(1).minimumScaleFactor(0.5)
                if n.midi >= 0 {
                    Text(String(format: "%+d cents", n.cents)).font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(abs(n.cents) <= 10 ? bGreen : Color.white)
                }
                Spacer()
                if ear.mine {
                    Text("WITH MY PLAYING").font(.system(size: 9, weight: .heavy)).padding(.horizontal, 5).padding(.vertical, 2)
                        .background(bCopper, in: RoundedRectangle(cornerRadius: 3)).foregroundStyle(.black)
                        .help("Your instrument's sound is in what the ear heard (MY PLAYING FEEDS THE VISUALS is on)")
                }
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.white.opacity(0.12))
                    Rectangle().fill(bGreen).frame(width: g.size.width * n.confidence)
                }
            }
            .frame(height: 3)
            .help("How sure the ear is: \(Int(n.confidence * 100)) %")
            HStack(spacing: 14) {
                label("NOTES", n.notes.isEmpty ? "–" : n.notes.map { PitchNow.name($0) }.joined(separator: " "))
                label("BASS", n.bass >= 0 ? PitchNow.name(n.bass) : "–")
                label("KEY", n.key.isEmpty ? "listening" : n.key)
            }
            HStack(spacing: 8) {
                Button { ear.on.toggle() } label: {
                    Text(ear.on ? "LISTENING" : "NOT LISTENING").font(.system(size: 10, weight: .heavy)).frame(width: 110, height: 20)
                        .background(ear.on ? bGreen : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(ear.on ? Color.clear : Color.white, lineWidth: 1))
                        .foregroundStyle(ear.on ? Color.black : Color.white)
                }
                .buttonStyle(.plain).help("The ear on (green) or off (white)")
                Button { ear.steady.toggle() } label: {
                    Text(ear.steady ? "STEADY" : "FAST").font(.system(size: 10, weight: .heavy)).frame(width: 58, height: 20)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white, lineWidth: 1)).foregroundStyle(.white)
                }
                .buttonStyle(.plain).help("STEADY: a chord name stays at least 0.6 s and changes only when the new chord wins clearly. FAST: changes after 0.2 s")
                Text("A =").font(.system(size: 10)).foregroundStyle(.white.opacity(0.6))
                Stepper(value: $ear.aRef, in: 400...480, step: 1) {
                    Text("\(Int(ear.aRef)) Hz").font(.system(size: 11).monospacedDigit()).foregroundStyle(.white)
                }
                .help("The tuning the note names are measured against (440 Hz standard)")
                Spacer()
            }
        }
    }
    private func label(_ t: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(t).font(.system(size: 8, weight: .bold)).foregroundStyle(.white.opacity(0.5))
            Text(v).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
        }
    }
}
