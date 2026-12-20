// VideoRec.swift: the RECORDER (v8, 20.12.2026). Marko: "Please update my VJ app with the recorder. And in the recorder screen I can
// choose which layers of visualization I am recording, and also which resolution and which frame rate I am recording ... when I
// record, E16 or Novation keyboard are not recorded, only shown on the screen."
// The recorder screen (REC in the top bar): layers (visualization, custom pattern, image, text; each a switch, green on / white off),
// resolution (1920x1080 default, full HD rule; 1280x720), frame rate (25 default, 30, 50, 60), format (ProRes 422 .mov or H.264 .mp4),
// REC / STOP, time, frames written, frames dropped, the file. Files: ~/Movies/VJ Mantra/.
// How: web/rec.js draws the chosen layers only into an NV12 frame right after each render and sends it over a WebSocket to this
// file's listener (127.0.0.1, a free port); AVAssetWriter writes it at exactly frame n / fps. A frame the page could not give in
// time is written as the frame before (the time stays right) and counted as dropped. Measured on this Mac before building
// (VJ_MANTRA_PRIVATE tools/rec_page_test.py, the real stage page in a WKWebView): 1080p 25 fps, 0 dropped of 99.
// Nothing outside the page (E16, Novation, help line, hover marks, panels) can reach the file: it is SwiftUI, not in the page.
// The take (Recorder.swift: sound + knob moves for an exact offline render) can run beside it: the switch "Also keep the take".
import Foundation
import AVFoundation
import CoreVideo
import Network
import SwiftUI
import AppKit
import WebKit
import QuartzCore

final class VideoRec: ObservableObject {
    static let shared = VideoRec()
    static let layerNames: [(String, String)] = [("visualization", "Visualization"), ("pattern", "Custom pattern"), ("image", "Image"), ("text", "Text")]
    static let sizes = ["1920x1080", "1280x720"]
    static let rates = [25, 30, 50, 60]
    static let formats: [(String, String)] = [("prores", "ProRes 422"), ("h264", "H.264")]

    // the choices, kept between starts
    @Published var layers: [String: Bool] { didSet { save() } }
    @Published var size: String { didSet { save() } }
    @Published var fps: Int { didSet { save(); Transition.shared.push() } }
    @Published var format: String { didSet { save() } }
    @Published var alsoTake: Bool { didSet { save() } }
    // the state
    @Published private(set) var recording = false
    @Published private(set) var finishing = false
    @Published private(set) var seconds: Double = 0
    @Published private(set) var written = 0
    @Published private(set) var dropped = 0
    @Published private(set) var file = ""
    @Published private(set) var note = ""
    @Published private(set) var port: UInt16 = 0

    private let ud = UserDefaults.standard
    private init() {
        let l = ud.dictionary(forKey: "rec.layers") as? [String: Bool]
        layers = l ?? ["visualization": true, "pattern": true, "image": true, "text": true]
        size = ud.string(forKey: "rec.size").flatMap { VideoRec.sizes.contains($0) ? $0 : nil } ?? "1920x1080"
        let f = ud.integer(forKey: "rec.fps"); fps = VideoRec.rates.contains(f) ? f : 25
        format = ud.string(forKey: "rec.format") == "h264" ? "h264" : "prores"
        alsoTake = ud.bool(forKey: "rec.take")
    }
    private func save() {
        ud.set(layers, forKey: "rec.layers"); ud.set(size, forKey: "rec.size"); ud.set(fps, forKey: "rec.fps")
        ud.set(format, forKey: "rec.format"); ud.set(alsoTake, forKey: "rec.take")
    }
    var folder: String { NSString(string: "~/Movies/VJ Mantra").expandingTildeInPath }
    var dims: (Int, Int) {
        let p = size.split(separator: "x").compactMap { Int($0) }
        return p.count == 2 ? (p[0] & ~3, p[1] & ~1) : (1920, 1080)
    }

    // MARK: the socket the page sends the frames to
    private var listener: NWListener?
    private let netQ = DispatchQueue(label: "vjmantra.rec.net")
    private let writeQ = DispatchQueue(label: "vjmantra.rec.write")
    func listen() {
        guard listener == nil else { return }
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = 64 << 20
        let params = NWParameters.tcp
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        guard let l = try? NWListener(using: params) else { note = "the recorder socket could not open"; return }
        l.stateUpdateHandler = { [weak self, weak l] st in
            if case .ready = st, let p = l?.port?.rawValue { DispatchQueue.main.async { self?.port = p } }
            if case .failed = st { DispatchQueue.main.async { self?.note = "the recorder socket failed"; self?.listener = nil } }
        }
        l.newConnectionHandler = { [weak self] c in
            c.start(queue: self?.netQ ?? .main)
            self?.receive(c)
        }
        l.start(queue: netQ)
        listener = l
    }
    private func receive(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, ctx, _, err in
            guard let self else { return }
            if let data, data.count >= 16 { self.frame(data) }
            let close = (ctx?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata)?.opcode == .close
            if close || err != nil { c.cancel(); DispatchQueue.main.async { self.socketClosed() }; return }
            self.receive(c)
        }
    }
    private static func u32(_ d: Data, _ o: Int) -> Int {
        let i = d.startIndex + o
        return Int(d[i]) | Int(d[i + 1]) << 8 | Int(d[i + 2]) << 16 | Int(d[i + 3]) << 24
    }
    private func frame(_ d: Data) {
        guard VideoRec.u32(d, 0) == 0x3152_4A56 else { return }                 // "VJR1"
        let ix = VideoRec.u32(d, 4), w = VideoRec.u32(d, 8), h = VideoRec.u32(d, 12)
        writeQ.async { self.write(ix, w, h, d) }
    }

    // MARK: the writer (writeQ only)
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var W = 1920, H = 1080, rate = 25
    private var next = 0
    private var lastPB: CVPixelBuffer?
    private var wWritten = 0, wDropped = 0
    private var wError = ""

    private func makeWriter(url: URL, prores: Bool) -> String? {
        do {
            let w = try AVAssetWriter(outputURL: url, fileType: prores ? .mov : .mp4)
            var s: [String: Any] = [AVVideoCodecKey: prores ? AVVideoCodecType.proRes422 : AVVideoCodecType.h264,
                                    AVVideoWidthKey: W, AVVideoHeightKey: H,
                                    AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                                                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                                                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]]
            if !prores {
                let bits = min(80_000_000, max(12_000_000, Int(Double(W * H * rate) * 0.8)))    // 1080p25 about 41 Mbit/s
                s[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: bits, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                                                      AVVideoExpectedSourceFrameRateKey: rate, AVVideoMaxKeyFrameIntervalKey: rate * 2]
            }
            let i = AVAssetWriterInput(mediaType: .video, outputSettings: s)
            i.expectsMediaDataInRealTime = true
            let a = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: i, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()])
            guard w.canAdd(i) else { return "the writer does not take this format" }
            w.add(i)
            guard w.startWriting() else { return "the writer did not start: \(w.error?.localizedDescription ?? "?")" }
            w.startSession(atSourceTime: .zero)
            writer = w; input = i; adaptor = a
            next = 0; lastPB = nil; wWritten = 0; wDropped = 0; wError = ""
            return nil
        } catch { return "the file could not be made: \(error.localizedDescription)" }
    }
    private func write(_ ix: Int, _ w: Int, _ h: Int, _ d: Data) {
        guard let adaptor, w == W, h == H, d.count >= 16 + W * H * 3 / 2, ix >= next else { return }
        var pbo: CVPixelBuffer?
        if let pool = adaptor.pixelBufferPool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pbo) }
        else { CVPixelBufferCreate(nil, W, H, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &pbo) }
        guard let pb = pbo else { return }
        CVPixelBufferLockBaseAddress(pb, [])
        d.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            let src = base.advanced(by: 16)
            if let y = CVPixelBufferGetBaseAddressOfPlane(pb, 0) {
                let yb = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
                for r in 0..<H { memcpy(y.advanced(by: r * yb), src.advanced(by: r * W), W) }
            }
            if let uv = CVPixelBufferGetBaseAddressOfPlane(pb, 1) {
                let ub = CVPixelBufferGetBytesPerRowOfPlane(pb, 1), s2 = src.advanced(by: W * H)
                for r in 0..<(H / 2) { memcpy(uv.advanced(by: r * ub), s2.advanced(by: r * W), W) }
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        // the frames the page could not give in time: the frame before, again, so the time stays right (counted as dropped)
        while next < ix { _ = append(lastPB ?? pb, next); wDropped += 1; next += 1 }
        if append(pb, ix) { wWritten += 1 } else { wDropped += 1 }
        next = ix + 1; lastPB = pb
    }
    private func append(_ pb: CVPixelBuffer, _ i: Int) -> Bool {
        guard let input, let adaptor else { return false }
        var n = 0
        while !input.isReadyForMoreMediaData && n < 40 { usleep(2000); n += 1 }        // at most 80 ms
        guard input.isReadyForMoreMediaData else { return false }
        let ok = adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(rate)))
        if !ok, let e = writer?.error { wError = e.localizedDescription }
        return ok
    }

    // MARK: start / stop
    private var t0: CFTimeInterval = 0
    private var clockOn = false
    private var asked = -1
    private var tick: Timer?
    private var run = 0                     // which recording (a late close of an old one finishes nothing)

    /// Stage.tick: the frame of the file this tick should capture (-1: none)
    func due() -> Int {
        guard recording, clockOn, !finishing else { return -1 }
        let ix = Int((CACurrentMediaTime() - t0) * Double(fps))
        if ix > asked { asked = ix; return ix }
        return -1
    }

    /// v14: the recording's frame position now (fractional), -1 when not recording: the page's transitions count frames by it
    func framePos() -> Double {
        guard recording, clockOn, !finishing else { return -1 }
        return (CACurrentMediaTime() - t0) * Double(fps)
    }

    @discardableResult
    func start() -> String? {
        guard !recording, !finishing else { return "already recording" }
        guard Stage.shared.ready else { return "the stage is not ready yet" }
        guard port != 0 else { listen(); return "the recorder socket is not ready yet: try again in a second" }
        guard layers.values.contains(true) else { return "no layer chosen: switch at least one on" }
        (W, H) = dims; rate = fps
        do { try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true) } catch { return "cannot make \(folder)" }
        let stamp = DateFormatter(); stamp.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let prores = format == "prores"
        let path = folder + "/VJ Mantra \(stamp.string(from: Date())) \(W)x\(H) \(rate)fps" + (prores ? ".mov" : ".mp4")
        var err: String?
        writeQ.sync { err = makeWriter(url: URL(fileURLWithPath: path), prores: prores) }
        if let err { return err }
        run += 1
        let me = run
        file = path; note = "starting"; seconds = 0; written = 0; dropped = 0
        recording = true; finishing = false; clockOn = false; asked = -1
        let chosen = layers
        Stage.shared.setTickRate(rate <= 30 ? rate * 2 : rate)          // 25 -> 50 ticks a second (every second one is a frame)
        Stage.shared.callAsync("return await VJRec.start(o)", ["o": ["port": Int(port), "w": W, "h": H, "layers": chosen]]) { [weak self] r in
            guard let self, self.run == me, self.recording else { return }
            let j = Stage.obj(r as? String)
            if (j?["ok"] as? Bool) == true {
                self.t0 = CACurrentMediaTime(); self.clockOn = true; self.note = ""
                if self.alsoTake, !Recorder.shared.recording { if let e = Recorder.shared.start() { self.note = "take: " + e } }
            } else {
                self.note = (j?["error"] as? String) ?? "the stage did not start recording"
                self.abort()
            }
        }
        tick?.invalidate()
        tick = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.refresh() }
        return nil
    }
    private func refresh() {
        if clockOn && !finishing { seconds = CACurrentMediaTime() - t0 }
        writeQ.async { [weak self] in
            guard let self else { return }
            let w = self.wWritten, d = self.wDropped, e = self.wError
            DispatchQueue.main.async { self.written = w; self.dropped = d; if !e.isEmpty { self.note = e } }
        }
    }
    private func abort() {
        Stage.shared.run("VJRec.stop()")
        Stage.shared.setTickRate(60)
        writeQ.sync { writer?.cancelWriting(); writer = nil; input = nil; adaptor = nil; lastPB = nil }
        try? FileManager.default.removeItem(atPath: file)
        tick?.invalidate(); tick = nil
        recording = false; finishing = false; clockOn = false
    }

    func stop() {
        guard recording, !finishing else { return }
        finishing = true; clockOn = false
        seconds = CACurrentMediaTime() - t0
        if Recorder.shared.recording { _ = Recorder.shared.stop() }
        Stage.shared.run("VJRec.stop()")                                // the page closes the socket after what it has buffered
        Stage.shared.setTickRate(60)
        let me = run
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in if self?.run == me { self?.finish() } }
    }
    private func socketClosed() { if finishing { finish() } }
    private func finish() {
        guard recording, finishing else { return }
        recording = false
        let me = run
        writeQ.async { [weak self] in
            guard let self, let w = self.writer, let i = self.input else { return }
            i.markAsFinished()
            w.finishWriting { self.writeQ.async {
                let ok = w.status == .completed, e = w.error?.localizedDescription ?? ""
                self.writer = nil; self.input = nil; self.adaptor = nil; self.lastPB = nil
                let wr = self.wWritten, dr = self.wDropped
                DispatchQueue.main.async {
                    guard self.run == me else { return }
                    self.written = wr; self.dropped = dr
                    self.note = ok ? "saved" : "the file did not close: " + e
                    self.finishing = false
                    self.tick?.invalidate(); self.tick = nil
                }
            } }
        }
    }
    func toggle() -> String? { if recording { stop(); return nil } else { return start() } }

    var json: [String: Any] {
        ["on": recording, "finishing": finishing, "seconds": seconds, "written": written, "dropped": dropped, "file": file, "note": note,
         "layers": layers, "size": size, "fps": fps, "format": format, "also_take": alsoTake, "folder": folder, "take": Recorder.shared.json]
    }
    /// POST /record {on?, layers?: {visualization, pattern, image, text}, size?, fps?, format?: prores|h264, take?: bool}
    func route(_ b: [String: Any]) -> [String: Any] {
        if !recording && !finishing {
            if let l = b["layers"] as? [String: Any] { var x = layers; for (k, v) in l where x[k] != nil { x[k] = (v as? Bool) ?? x[k] }; layers = x }
            if let s = b["size"] as? String, VideoRec.sizes.contains(s) { size = s }
            if let f = (b["fps"] as? NSNumber)?.intValue, VideoRec.rates.contains(f) { fps = f }
            if let f = b["format"] as? String, f == "prores" || f == "h264" { format = f }
            if let t = b["take"] as? Bool { alsoTake = t }
        }
        let want = (b["on"] as? Bool) ?? !recording
        var e: String?
        if want && !recording { e = start() } else if !want && recording { stop() }
        var j = json; j["ok"] = e == nil; if let e { j["error"] = e }
        return j
    }
}

// MARK: the recorder screen
private let onGreen = Color(red: 0x33 / 255.0, green: 0xD1 / 255.0, blue: 0x7A / 255.0)

struct RecButton: View {
    @ObservedObject var rec = VideoRec.shared
    @State private var open = false
    var body: some View {
        Button { open.toggle() } label: {
            Text(rec.recording ? String(format: "REC %d:%02d", Int(rec.seconds) / 60, Int(rec.seconds) % 60) : "REC")
                .font(.system(size: 12, weight: .heavy).monospacedDigit()).frame(width: 74, height: 22)
                .background(rec.recording ? onGreen : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(rec.recording ? Color.clear : Color.white, lineWidth: 1))
                .foregroundStyle(rec.recording ? Color.black : Color.white)
        }
        .buttonStyle(.plain)
        .help("The recorder: choose the layers, the resolution and the frame rate, then REC. Only the picture is recorded, never the controls.")
        .popover(isPresented: $open, arrowEdge: .bottom) { RecorderPanel().frame(width: 420) }
    }
}

/// a choice pill: green when on, white when off
private struct Pill: View {
    let title: String
    let on: Bool
    var enabled = true
    let act: () -> Void
    var body: some View {
        Button(action: act) {
            Text(title).font(.system(size: 12, weight: .semibold)).padding(.horizontal, 10).frame(height: 24)
                .background(on ? onGreen : Color.white, in: RoundedRectangle(cornerRadius: 5))
                .foregroundStyle(Color.black)
        }
        .buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.5)
    }
}

struct RecorderPanel: View {
    @ObservedObject var rec = VideoRec.shared
    @State private var err = ""
    var body: some View {
        let idle = !rec.recording && !rec.finishing
        VStack(alignment: .leading, spacing: 12) {
            Text("RECORDER").font(.system(size: 14, weight: .heavy)).tracking(1).foregroundStyle(.white)
            row("Layers") {
                HStack(spacing: 6) {
                    ForEach(VideoRec.layerNames, id: \.0) { item in
                        Pill(title: item.1, on: rec.layers[item.0] ?? false, enabled: idle) { rec.layers[item.0] = !(rec.layers[item.0] ?? false) }
                    }
                }
            }
            row("Resolution") {
                HStack(spacing: 6) { ForEach(VideoRec.sizes, id: \.self) { s in Pill(title: s, on: rec.size == s, enabled: idle) { rec.size = s } } }
            }
            row("Frame rate") {
                HStack(spacing: 6) { ForEach(VideoRec.rates, id: \.self) { f in Pill(title: "\(f)", on: rec.fps == f, enabled: idle) { rec.fps = f } } }
            }
            row("Format") {
                HStack(spacing: 6) { ForEach(VideoRec.formats, id: \.0) { item in Pill(title: item.1, on: rec.format == item.0, enabled: idle) { rec.format = item.0 } } }
            }
            row("Take") {
                Pill(title: "Also keep the take (sound + knob moves)", on: rec.alsoTake, enabled: idle) { rec.alsoTake.toggle() }
            }
            HStack(spacing: 12) {
                Button {
                    err = rec.toggle() ?? ""
                } label: {
                    Text(rec.recording ? (rec.finishing ? "SAVING" : "STOP") : "REC")
                        .font(.system(size: 15, weight: .heavy)).frame(width: 96, height: 34)
                        .background(rec.recording ? onGreen : Color.white, in: RoundedRectangle(cornerRadius: 6))
                        .foregroundStyle(Color.black)
                }
                .buttonStyle(.plain).disabled(rec.finishing)
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(format: "%d:%02d", Int(rec.seconds) / 60, Int(rec.seconds) % 60))
                        .font(.system(size: 18, weight: .bold).monospacedDigit()).foregroundStyle(.white)
                    Text("frames \(rec.written)   dropped \(rec.dropped)")
                        .font(.system(size: 11).monospacedDigit()).foregroundStyle(rec.dropped > 0 ? Color.orange : Color.white.opacity(0.7))
                }
            }
            if !rec.file.isEmpty {
                HStack {
                    Text(rec.file.replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(.system(size: 11)).foregroundStyle(.white.opacity(0.8))
                        .lineLimit(2).textSelection(.enabled)
                    Spacer()
                    Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: rec.file)]) }
                        .disabled(rec.recording)
                }
            }
            let msg = err.isEmpty ? rec.note : err
            if !msg.isEmpty { Text(msg).font(.system(size: 11)).foregroundStyle(msg == "saved" ? onGreen : Color.orange) }
            Text("Only the chosen layers go into the file: the E16, the keyboard, the help line and every control are never recorded. A layer fed into the visualization is part of it; switched off here, it is not fed while recording.")
                .font(.system(size: 10)).foregroundStyle(.white.opacity(0.55)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(Color(red: 0.07, green: 0.07, blue: 0.08).opacity(0.96))
        .preferredColorScheme(.dark)
    }
    private func row<C: View>(_ t: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(t.uppercased()).font(.system(size: 10, weight: .bold)).tracking(0.8).foregroundStyle(.white.opacity(0.6))
            c()
        }
    }
}
