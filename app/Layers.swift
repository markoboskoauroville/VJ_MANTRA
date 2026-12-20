// Layers.swift: VJ8 LAYERS (19.12.2026). Marko, 19.12.2026 18:55: "Please to VJ add loading the custom pattern, custom image and
// also displaying text. Custom image is similar as what we did with [didgeridoo]."
// Three layers over / inside the preset, drawn by web/layers.js: IMAGE (PNG/JPG/SVG, alpha kept), PATTERN (any *.pattern.json,
// the didgeridoo built in), TEXT (sans, colour). Each: on/off, way MILK (fed into the feedback buffer, the preset moves it) or
// TOP (clean on top), size, x, y, opacity per way, a thin dark edge. Loaded three ways: the LAYERS button (Load...), drag and drop
// onto the stage (the page catches the file and tells us), and the API (GET/POST /layers, routed from Api.swift).
// Kept between starts: the settings in UserDefaults "layers.v1", the files copied to ~/Library/Application Support/VJ Mantra/layers.
// Every change goes into the take log ~/.mantra/vjmantra_takelog.jsonl (one json a line; coalesced while a slider moves).
import AppKit
import SwiftUI
import WebKit
import Combine
import UniformTypeIdentifiers

struct LayerState: Equatable {
    var on = false, way = "milk", size = 0.6, x = 0.5, y = 0.5, opMilk = 0.35, opTop = 1.0, edge = false
    var name = "", loaded = false, text = "", colour = "#ffffff"
    var opacity: Double { way == "milk" ? opMilk : opTop }
    var opts: [String: Any] {
        var o: [String: Any] = ["on": on, "way": way, "size": size, "x": x, "y": y, "op": ["milk": opMilk, "top": opTop], "edge": edge, "name": name]
        if !text.isEmpty || colour != "#ffffff" { o["text"] = text; o["colour"] = colour }
        return o
    }
    init() {}
    init(_ d: [String: Any]) {
        func n(_ k: String) -> Double? { (d[k] as? NSNumber)?.doubleValue }
        on = d["on"] as? Bool ?? false; way = d["way"] as? String ?? "milk"; edge = d["edge"] as? Bool ?? false
        size = n("size") ?? 0.6; x = n("x") ?? 0.5; y = n("y") ?? 0.5
        if let op = d["op"] as? [String: Any] { opMilk = (op["milk"] as? NSNumber)?.doubleValue ?? 0.35; opTop = (op["top"] as? NSNumber)?.doubleValue ?? 1 }
        name = d["name"] as? String ?? ""; loaded = d["loaded"] as? Bool ?? false
        text = d["text"] as? String ?? ""; colour = d["colour"] as? String ?? "#ffffff"
    }
    var json: [String: Any] { var o = opts; o["loaded"] = loaded; o["opacity"] = opacity; o["text"] = text; o["colour"] = colour; return o }
}

final class Layers: NSObject, ObservableObject, WKScriptMessageHandler {
    static let shared = Layers()
    static let kinds = ["image", "pattern", "text"]
    /// presets where a fed (milk) layer shows; big comp shaders hide it (VJ6 lesson)
    static let showsFed = ["Rovastar - Oozing Resistance", "Rovastar + Geiss - Hurricane Nightmare", "Krash + Illusion - Spiral Movement"]
    @Published var image = LayerState()
    @Published var pattern = LayerState()
    @Published var text = LayerState()
    private var bag: Set<AnyCancellable> = []
    private var installed = false
    private var logTimer: Timer?
    private var pendingLog: [String: Any] = [:]

    let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VJ Mantra/layers", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    override init() {
        super.init()
        let saved = (UserDefaults.standard.dictionary(forKey: "layers.v1") ?? [:])
        if let d = saved["image"] as? [String: Any] { image = LayerState(d) } else { image.on = true }
        if let d = saved["pattern"] as? [String: Any] { pattern = LayerState(d) } else { pattern.size = 1; pattern.on = true }
        if let d = saved["text"] as? [String: Any] { text = LayerState(d) } else { text.size = 0.12; text.y = 0.85; text.on = true }
        image.loaded = false; pattern.loaded = false
        Stage.shared.$ready.receive(on: DispatchQueue.main).sink { [weak self] r in if r { self?.restore() } }.store(in: &bag)
    }

    subscript(kind: String) -> LayerState {
        get { kind == "image" ? image : kind == "pattern" ? pattern : text }
        set { if kind == "image" { image = newValue } else if kind == "pattern" { pattern = newValue } else { text = newValue } }
    }
    var anyOn: Bool { (image.on && image.loaded) || (pattern.on && pattern.loaded) || (text.on && !text.text.isEmpty) }

    // MARK: the page
    private var web: WKWebView { Stage.shared.web }
    private func call(_ body: String, _ args: [String: Any], done: (([String: Any]) -> Void)? = nil) {
        web.callAsyncJavaScript(body, arguments: args, in: nil, in: .page) { [weak self] res in
            guard case .success(let v) = res, let s = v as? String, let j = Stage.obj(s) else { return }
            self?.read(j); done?(j)
        }
    }
    private func read(_ j: [String: Any]) {
        for k in Layers.kinds { if let d = j[k] as? [String: Any] { var st = LayerState(d); if k == "text" { st.loaded = !st.text.isEmpty }; if self[k] != st { self[k] = st } } }
    }
    /// after the stage is up: the drop door, then every layer as it was at the last quit
    private func restore() {
        if !installed {
            web.configuration.userContentController.removeScriptMessageHandler(forName: "layers")
            web.configuration.userContentController.add(self, name: "layers")
            installed = true
        }
        let img = image, pat = pattern, txt = text
        call("return vj.layers.set('text', o)", ["o": txt.opts])
        if let f = stored("image") { loadImage(f, keep: img, copy: false) } else { call("return vj.layers.set('image', o)", ["o": img.opts]) }
        if let f = stored("pattern") { loadPattern(f, keep: pat, copy: false) }
        else if pat.name.hasPrefix("didgeridoo") { call("return await vj.layers.pattern(null, o)", ["o": pat.opts]) }
        else { call("return vj.layers.set('pattern', o)", ["o": pat.opts]) }
    }
    private func stored(_ kind: String) -> URL? {
        (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?.first { $0.lastPathComponent.hasPrefix(kind + ".") }
    }
    private func keepFile(_ kind: String, data: Data, ext: String) -> URL? {
        if let old = stored(kind) { try? FileManager.default.removeItem(at: old) }
        let u = dir.appendingPathComponent("\(kind).\(ext.isEmpty ? "bin" : ext.lowercased())")
        return (try? data.write(to: u)) != nil ? u : nil
    }

    // MARK: loading
    @discardableResult
    func load(_ kind: String, path: String, source: String = "app") -> String? {
        let u = URL(fileURLWithPath: NSString(string: path).expandingTildeInPath)
        guard FileManager.default.fileExists(atPath: u.path) else { return "no such file: \(u.path)" }
        switch kind {
        case "image": loadImage(u, keep: nil, copy: true, source: source)
        case "pattern": loadPattern(u, keep: nil, copy: true, source: source)
        case "text":
            guard let s = try? String(contentsOf: u, encoding: .utf8) else { return "not text" }
            set("text", ["text": s.trimmingCharacters(in: .whitespacesAndNewlines), "on": true, "name": u.lastPathComponent], source: source)
        default: return "layer image, pattern or text"
        }
        return nil
    }
    private func loadImage(_ u: URL, keep: LayerState?, copy: Bool, source: String = "start") {
        guard let d = try? Data(contentsOf: u) else { return }
        let name = keep?.name.isEmpty == false ? keep!.name : u.lastPathComponent
        if copy { _ = keepFile("image", data: d, ext: u.pathExtension) }
        let mime = UTType(filenameExtension: u.pathExtension)?.preferredMIMEType ?? "image/png"
        var o = keep?.opts ?? ["on": true]; o["name"] = name
        call("return await vj.layers.image(u, o, n)", ["u": "data:\(mime);base64," + d.base64EncodedString(), "o": o, "n": name]) { [weak self] _ in
            if copy { self?.changed("image", source: source, event: "load \(name)") }
        }
    }
    private func loadPattern(_ u: URL, keep: LayerState?, copy: Bool, source: String = "start") {
        guard let s = try? String(contentsOf: u, encoding: .utf8) else { return }
        let name = keep?.name.isEmpty == false ? keep!.name : u.lastPathComponent
        if copy { _ = keepFile("pattern", data: Data(s.utf8), ext: "json") }
        var o = keep?.opts ?? ["on": true]; o["name"] = name
        call("return await vj.layers.pattern(j, o, n)", ["j": s, "o": o, "n": name]) { [weak self] j in
            if copy { self?.changed("pattern", source: source, event: "load \(name)") }
        }
    }
    func builtInPattern() {
        if let old = stored("pattern") { try? FileManager.default.removeItem(at: old) }
        call("return await vj.layers.pattern(null, o)", ["o": ["on": true]]) { [weak self] _ in self?.changed("pattern", source: "app", event: "load didgeridoo") }
    }
    func clear(_ kind: String, source: String = "app") {
        if kind != "text", let old = stored(kind) { try? FileManager.default.removeItem(at: old) }
        call("return vj.layers.clear(k)", ["k": kind]) { [weak self] _ in self?.changed(kind, source: source, event: "clear") }
    }
    /// any setting: on, way, size, x, y, opacity (of the way it is in), op {milk, top}, edge, text, colour, name
    func set(_ kind: String, _ opts: [String: Any], source: String = "app") {
        call("return vj.layers.set(k, o)", ["k": kind, "o": opts]) { [weak self] _ in self?.changed(kind, source: source, event: "set") }
    }
    func pick(_ kind: String) {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = false; p.canChooseDirectories = false
        let types: [UTType] = kind == "image" ? [.png, .jpeg, .svg, .gif, .webP, .image] : kind == "pattern" ? [.json] : [.plainText]
        p.allowedContentTypes = types
        p.message = kind == "pattern" ? "A *.pattern.json (the format of didgeridoo.pattern.json)" : ""
        if p.runModal() == .OK, let u = p.url { load(kind, path: u.path) }
    }

    // a file dropped onto the stage: the page has shown it already; keep it for the next start
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let d = m.body as? [String: Any], let kind = d["kind"] as? String, let name = d["name"] as? String else { return }
        let data = d["data"] as? String ?? ""
        if kind == "image", let comma = data.firstIndex(of: ","), let bytes = Data(base64Encoded: String(data[data.index(after: comma)...])) {
            _ = keepFile("image", data: bytes, ext: (name as NSString).pathExtension)
        } else if kind == "pattern" { _ = keepFile("pattern", data: Data(data.utf8), ext: "json") }
        call("return vj.layers.state()", [:]) { [weak self] _ in self?.changed(kind, source: "drop", event: "load \(name)") }
    }

    // MARK: kept and logged
    private func changed(_ kind: String, source: String, event: String) {
        var all: [String: Any] = [:]
        for k in Layers.kinds { var o = self[k].opts; o.removeValue(forKey: "loaded"); o["text"] = self[k].text; o["colour"] = self[k].colour; all[k] = o }
        UserDefaults.standard.set(all, forKey: "layers.v1")
        VJ.shared.touch(source: source)
        Recorder.shared.log("layer", ["layer": kind, "state": self[kind].json, "event": event])      // VJ4: in the take
        pendingLog = ["t": ISO8601DateFormatter().string(from: Date()), "what": "layer", "layer": kind, "event": event,
                      "source": source, "preset": VJ.shared.preset, "state": self[kind].json]
        logTimer?.invalidate()
        logTimer = Timer.scheduledTimer(withTimeInterval: event == "set" ? 0.6 : 0, repeats: false) { [weak self] _ in self?.writeLog() }
    }
    private func writeLog() {
        guard !pendingLog.isEmpty, let d = try? JSONSerialization.data(withJSONObject: pendingLog, options: [.sortedKeys]) else { return }
        pendingLog = [:]
        let path = NSString(string: "~/.mantra/vjmantra_takelog.jsonl").expandingTildeInPath
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(d); h.write(Data("\n".utf8)); try? h.close() }
        else { var x = d; x.append(Data("\n".utf8)); try? x.write(to: URL(fileURLWithPath: path)) }
    }

    // MARK: API (Api.swift routes every /layers path here)
    var json: [String: Any] {
        var j: [String: Any] = [:]
        for k in Layers.kinds { j[k] = self[k].json }
        j["fed_shows_in"] = Layers.showsFed
        return j
    }
    func route(_ method: String, _ path: String, _ body: [String: Any]) -> [String: Any]? {
        guard path == "/layers" || path == "/layers/" else { return nil }
        if method == "GET" { var j = json; j["ok"] = true; return j }
        guard method == "POST" else { return nil }
        let kind = (body["layer"] as? String ?? "").lowercased()
        guard Layers.kinds.contains(kind) else { return ["ok": false, "error": "layer: image | pattern | text"] }
        if body["clear"] as? Bool == true { clear(kind, source: "api") }
        if let p = body["path"] as? String, let err = load(kind, path: p, source: "api") { return ["ok": false, "error": err] }
        if kind == "pattern", body["builtin"] as? Bool == true { builtInPattern() }
        var o = body; for k in ["layer", "path", "clear", "builtin"] { o.removeValue(forKey: k) }
        if !o.isEmpty { set(kind, o, source: "api") }
        var j = json; j["ok"] = true; j["note"] = "applied on the stage within a frame; GET /layers to read it back"
        return j
    }
}

// MARK: the LAYERS button and its panel
struct LayersButton: View {
    @ObservedObject var L = Layers.shared
    @ObservedObject var ui = UIState.shared
    var body: some View {
        Button { Act.run("layers.panel") } label: {
            Text("LAYERS").font(.system(size: 12, weight: .heavy)).frame(width: 66, height: 22)
                .background(L.anyOn ? Color(red: 0.2, green: 0.82, blue: 0.48) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(L.anyOn ? Color.clear : Color.white, lineWidth: 1))
                .foregroundStyle(L.anyOn ? Color.black : Color.white)
        }
        .buttonStyle(.plain)
        .help("A picture, a pattern or text in the picture. Load here, or drop the file onto the stage.")
        .popover(isPresented: $ui.layersOpen, arrowEdge: .bottom) { LayersPanel().frame(width: 380) }
    }
}

struct LayersPanel: View {
    @ObservedObject var L = Layers.shared
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                LayerSection(kind: "image", title: "IMAGE", loadTitle: "Load picture…")
                Divider()
                LayerSection(kind: "pattern", title: "PATTERN", loadTitle: "Load pattern…")
                Divider()
                LayerSection(kind: "text", title: "TEXT", loadTitle: "Load .txt…")
                Text("Drop a picture, a *.pattern.json or a .txt onto the stage to load it.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }.padding(14)
        }.frame(maxHeight: 640)
        // strategy 19.12.2026: readable on any picture, a near-solid dark ground like the knob panel (VJ3 solidPanel), never see-through
        .background(Color(red: 0.07, green: 0.07, blue: 0.08).opacity(0.96))
        .environment(\.colorScheme, .dark)
    }
}

struct LayerSection: View {
    let kind: String, title: String, loadTitle: String
    @ObservedObject var L = Layers.shared
    private static let green = Color(red: 0x33 / 255.0, green: 0xD1 / 255.0, blue: 0x7A / 255.0)
    private var s: LayerState { L[kind] }
    private func put(_ o: [String: Any]) { L.set(kind, o) }
    private func slider(_ label: String, _ v: Double, _ r: ClosedRange<Double>, _ key: String) -> some View {
        HStack {
            Text(label).font(.system(size: 11)).frame(width: 58, alignment: .leading)
            Slider(value: Binding(get: { v }, set: { put([key: $0]) }), in: r)
            Text(String(format: "%.2f", v)).font(.system(size: 11).monospacedDigit()).frame(width: 34)
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.system(size: 12, weight: .heavy))
                Button { put(["on": !s.on]) } label: {
                    Text(s.on ? "ON" : "OFF").font(.system(size: 11, weight: .heavy)).frame(width: 40, height: 20)
                        .background(s.on ? Self.green : Color.white, in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(Color.black)
                }.buttonStyle(.plain)
                Spacer()
                if kind == "pattern" { Button("Didgeridoo") { L.builtInPattern() }.help("The built-in didgeridoo pattern") }
                Button(loadTitle) { L.pick(kind) }
                Button { L.clear(kind) } label: { Image(systemName: "xmark.circle") }.buttonStyle(.plain).help("Take this layer away")
            }
            if kind == "text" {
                TextField("Text on the picture", text: Binding(get: { s.text }, set: { put(["text": $0]) }), axis: .vertical)
                    .lineLimit(1...4).textFieldStyle(.roundedBorder)
                ColorPicker("Colour", selection: Binding(get: { Color(hex: s.colour) }, set: { put(["colour": $0.hexString]) }), supportsOpacity: false)
                    .font(.system(size: 11))
            } else {
                Text(s.loaded ? s.name : "nothing loaded").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Picker("", selection: Binding(get: { s.way }, set: { put(["way": $0]) })) {
                Text("Fed into the visualization").tag("milk")
                Text("Clean on top").tag("top")
            }.pickerStyle(.segmented).labelsHidden()
                .help("Fed: the preset's own motion smears and spins it (like the didgeridoo). Presets with big shaders hide it; it shows in "
                      + Layers.showsFed.joined(separator: ", ") + ". Clean on top: laid over the picture untouched.")
            slider("Size", s.size, kind == "text" ? 0.02...0.5 : 0.05...2, "size")
            slider("Left–right", s.x, 0...1, "x")
            slider("Up–down", s.y, 0...1, "y")
            slider(s.way == "milk" ? "Feed" : "Opacity", s.opacity, 0...1, "opacity")
            Toggle("Thin dark edge", isOn: Binding(get: { s.edge }, set: { put(["edge": $0]) })).font(.system(size: 11))
                .help("A thin dark edge around it, so it reads on a bright picture")
        }
    }
}

extension Color {
    init(hex: String) {
        let v = Int(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0xFFFFFF
        self.init(red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255)
    }
    var hexString: String {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return "#ffffff" }
        return String(format: "#%02x%02x%02x", Int(round(c.redComponent * 255)), Int(round(c.greenComponent * 255)), Int(round(c.blueComponent * 255)))
    }
}
