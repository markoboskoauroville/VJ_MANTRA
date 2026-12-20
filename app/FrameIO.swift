// FrameIO.swift (v15, 20.12.2026): the two pieces every picture file of VJ Mantra goes through, shared by the live recorder
// (VideoRec.swift, the REC button and the ganged recording) and the CLEAN TAKE (CleanRender.swift).
//   FrameSocket  a WebSocket listener on 127.0.0.1 (a free port); the page (web/rec.js) sends one message per frame:
//                16-byte header ("VJR1" NV12 / "VJR2" BGRA with alpha, frame index, W, H; u32 little endian) + the pixels
//   FrameWriter  AVAssetWriter: ProRes 422 / H.264 from NV12, ProRes 4444 with alpha from BGRA; frame n at exactly n x the frame
//                duration (any rate: 25/1, 30000/1001 ...); a QuickTime timecode track (MANTRA_MANIFEST modules/timecode.md: every
//                recording carries time code; the format follows the time code, so H.264 goes into .mov too); a frame that never
//                came is the frame before again, counted and listed ("repeated"), so the length never drifts.
// Live (realtime): a frame that cannot be written at once is not waited for. Offline (the clean take): the socket reads the next
// frame only after this one is written, so the page waits (TCP back-pressure) and nothing is ever skipped.
import Foundation
import AVFoundation
import CoreVideo
import CoreMedia
import Network

final class FrameSocket {
    private var listener: NWListener?
    private let q: DispatchQueue
    /// the socket's queue: one frame (header + pixels). Offline: write it here, synchronously, before the next is read.
    var onFrame: ((Data) -> Void)?
    var onClose: (() -> Void)?
    var onPort: ((UInt16) -> Void)?
    var onFail: ((String) -> Void)?
    private(set) var port: UInt16 = 0

    init(label: String) { q = DispatchQueue(label: label) }

    func listen() {
        guard listener == nil else { return }
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = 64 << 20
        let params = NWParameters.tcp
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        guard let l = try? NWListener(using: params) else { onFail?("the frame socket could not open"); return }
        l.stateUpdateHandler = { [weak self, weak l] st in
            if case .ready = st, let p = l?.port?.rawValue { self?.port = p; self?.onPort?(p) }
            if case .failed = st { self?.listener = nil; self?.onFail?("the frame socket failed") }
        }
        l.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            c.start(queue: self.q)
            self.receive(c)
        }
        l.start(queue: q)
        listener = l
    }
    private func receive(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, ctx, _, err in
            guard let self else { return }
            if let data, data.count >= 16 { self.onFrame?(data) }
            let close = (ctx?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata)?.opcode == .close
            if close || err != nil { c.cancel(); self.onClose?(); return }
            self.receive(c)
        }
    }

    static func u32(_ d: Data, _ o: Int) -> Int {
        let i = d.startIndex + o
        return Int(d[i]) | Int(d[i + 1]) << 8 | Int(d[i + 2]) << 16 | Int(d[i + 3]) << 24
    }
    static let nv12Magic = 0x3152_4A56          // "VJR1"
    static let bgraMagic = 0x3252_4A56          // "VJR2"
    /// (bgra, frame index, w, h) or nil
    static func header(_ d: Data) -> (Bool, Int, Int, Int)? {
        let m = u32(d, 0)
        guard m == nv12Magic || m == bgraMagic else { return nil }
        return (m == bgraMagic, u32(d, 4), u32(d, 8), u32(d, 12))
    }
}

/// the time code a file starts with: a frame number since midnight in `quanta` frames a second (drop frame like the source)
struct StartTimecode {
    var frames: Int32
    var quanta: Int
    var dropFrame: Bool
    var text: String { StartTimecode.text(Int(frames), quanta: quanta, drop: dropFrame) }
    /// HH:MM:SS:FF (drop frame: HH:MM:SS;FF, the SMPTE count)
    static func text(_ n0: Int, quanta: Int, drop: Bool) -> String {
        var n = max(0, n0)
        let q = max(1, quanta)
        if drop && q >= 30 {                         // 29.97 / 59.94 drop frame: 2 (4) numbers skipped each minute but every tenth
            let d = q / 15                           // 2 at 30, 4 at 60
            let per10 = q * 600 - d * 9, per1 = q * 60 - d
            let tens = n / per10, rem = n % per10
            n += d * 9 * tens + (rem > d ? d * ((rem - d) / per1) : 0)
        }
        let ff = n % q, s = (n / q) % 60, m = (n / q / 60) % 60, h = (n / q / 3600) % 24
        return String(format: drop ? "%02d:%02d:%02d;%02d" : "%02d:%02d:%02d:%02d", h, m, s, ff)
    }
    /// the wall clock now, as the time code of a whole-rate recording (the module's rule for recordings with no source)
    static func wallClock(fps: Int) -> StartTimecode {
        let c = Calendar.current.dateComponents([.hour, .minute, .second, .nanosecond], from: Date())
        let ff = min(fps - 1, Int(Double(c.nanosecond ?? 0) / 1e9 * Double(fps)))
        let total = (((c.hour ?? 0) * 60 + (c.minute ?? 0)) * 60 + (c.second ?? 0)) * fps + ff
        return StartTimecode(frames: Int32(total), quanta: fps, dropFrame: false)
    }
}

final class FrameWriter {
    let W: Int, H: Int
    let dur: CMTime                 // one frame
    let bgra: Bool
    let realtime: Bool
    let url: URL
    let tc: StartTimecode?
    /// frames past this are not written (the ganged recording's out point); Int.max = no end
    var limit = Int.max
    private(set) var written = 0
    private(set) var repeats: [Int] = []
    private(set) var error = ""
    private(set) var next = 0
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var lastPB: CVPixelBuffer?

    /// codec: prores | prores4444 | h264 (always a QuickTime .mov: it carries the time code)
    init?(url: URL, codec: String, W: Int, H: Int, dur: CMTime, realtime: Bool, tc: StartTimecode?, failure: inout String) {
        self.url = url; self.W = W; self.H = H; self.dur = dur; self.realtime = realtime; self.tc = tc
        bgra = codec == "prores4444"
        try? FileManager.default.removeItem(at: url)
        do {
            let w = try AVAssetWriter(outputURL: url, fileType: .mov)
            let type: AVVideoCodecType = codec == "h264" ? .h264 : (bgra ? .proRes4444 : .proRes422)
            var s: [String: Any] = [AVVideoCodecKey: type, AVVideoWidthKey: W, AVVideoHeightKey: H,
                                    AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                                                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                                                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]]
            let fps = Double(dur.timescale) / Double(max(1, dur.value))
            if codec == "h264" {
                let bits = min(80_000_000, max(12_000_000, Int(Double(W * H) * fps * 0.8)))    // 1080p25 about 41 Mbit/s
                s[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: bits, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                                                      AVVideoExpectedSourceFrameRateKey: Int(fps.rounded()), AVVideoMaxKeyFrameIntervalKey: Int(fps.rounded()) * 2]
            }
            let i = AVAssetWriterInput(mediaType: .video, outputSettings: s)
            i.expectsMediaDataInRealTime = realtime
            let a = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: i, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: bgra ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()])
            guard w.canAdd(i) else { failure = "the writer does not take this format"; return nil }
            w.add(i)
            // the time code track (Webcam Recorder / MPA Lessons Analyzer Recorder.swift, the same way)
            var tcInput: AVAssetWriterInput?
            if let tc {
                var tcf: CMTimeCodeFormatDescription?
                CMTimeCodeFormatDescriptionCreate(allocator: nil, timeCodeFormatType: kCMTimeCodeFormatType_TimeCode32,
                    frameDuration: dur, frameQuanta: UInt32(tc.quanta),
                    flags: kCMTimeCodeFlag_24HourMax | (tc.dropFrame ? kCMTimeCodeFlag_DropFrame : 0), extensions: nil, formatDescriptionOut: &tcf)
                let t = AVAssetWriterInput(mediaType: .timecode, outputSettings: nil, sourceFormatHint: tcf)
                t.expectsMediaDataInRealTime = realtime
                if w.canAdd(t) { w.add(t); i.addTrackAssociation(withTrackOf: t, type: AVAssetTrack.AssociationType.timecode.rawValue); tcInput = t }
            }
            guard w.startWriting() else { failure = "the writer did not start: \(w.error?.localizedDescription ?? "?")"; return nil }
            w.startSession(atSourceTime: .zero)
            if let t = tcInput, let tc { FrameWriter.appendTimecode(t, frames: tc.frames, dur: dur) }
            writer = w; input = i; adaptor = a
        } catch { failure = "the file could not be made: \(error.localizedDescription)"; return nil }
    }

    private static func appendTimecode(_ t: AVAssetWriterInput, frames: Int32, dur: CMTime) {
        var be = frames.bigEndian
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: 4, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: 4, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let block else { return }
        CMBlockBufferReplaceDataBytes(with: &be, blockBuffer: block, offsetIntoDestination: 0, dataLength: 4)
        var timing = CMSampleTimingInfo(duration: dur, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var size = 4
        var sb: CMSampleBuffer?
        CMSampleBufferCreate(allocator: nil, dataBuffer: block, dataReady: true, makeDataReadyCallback: nil, refcon: nil,
            formatDescription: t.sourceFormatHint, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sb)
        var n = 0
        while !t.isReadyForMoreMediaData && n < 500 { usleep(2000); n += 1 }
        if let sb, t.isReadyForMoreMediaData { t.append(sb) }
        t.markAsFinished()
    }

    /// one message from the page (header + pixels). Frames before `next` are late and ignored.
    func write(_ d: Data) {
        guard let hd = FrameSocket.header(d) else { return }
        let ix = hd.1
        guard hd.0 == bgra, hd.2 == W, hd.3 == H, ix >= next, ix < limit else { return }
        guard d.count >= 16 + (bgra ? W * H * 4 : W * H * 3 / 2), let pb = pixelBuffer(d) else { return }
        // the frames the page could not give in time: the frame before, again, so the time stays right (counted and listed)
        while next < ix { _ = append(lastPB ?? pb, next); repeats.append(next); next += 1 }
        if append(pb, ix) { written += 1 } else { repeats.append(ix) }
        next = ix + 1; lastPB = pb
    }
    /// the end: every frame up to n (exclusive) is there; a missing one is the last picture again (listed as repeated)
    func pad(to n: Int) {
        guard let pb = lastPB else { return }
        while next < min(n, limit) { _ = append(pb, next); repeats.append(next); next += 1 }
    }
    private func pixelBuffer(_ d: Data) -> CVPixelBuffer? {
        var pbo: CVPixelBuffer?
        if let pool = adaptor?.pixelBufferPool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pbo) }
        else { CVPixelBufferCreate(nil, W, H, bgra ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &pbo) }
        guard let pb = pbo else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        d.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            let src = base.advanced(by: 16)
            if bgra {
                if let p = CVPixelBufferGetBaseAddress(pb) {
                    let bpr = CVPixelBufferGetBytesPerRow(pb)
                    for r in 0..<H { memcpy(p.advanced(by: r * bpr), src.advanced(by: r * W * 4), W * 4) }
                }
            } else {
                if let y = CVPixelBufferGetBaseAddressOfPlane(pb, 0) {
                    let yb = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
                    for r in 0..<H { memcpy(y.advanced(by: r * yb), src.advanced(by: r * W), W) }
                }
                if let uv = CVPixelBufferGetBaseAddressOfPlane(pb, 1) {
                    let ub = CVPixelBufferGetBytesPerRowOfPlane(pb, 1), s2 = src.advanced(by: W * H)
                    for r in 0..<(H / 2) { memcpy(uv.advanced(by: r * ub), s2.advanced(by: r * W), W) }
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        return pb
    }
    private func append(_ pb: CVPixelBuffer, _ i: Int) -> Bool {
        guard let input, let adaptor else { return false }
        var n = 0
        let most = realtime ? 40 : 15000                          // live: at most 80 ms; offline: wait (up to 30 s)
        while !input.isReadyForMoreMediaData && n < most { usleep(2000); n += 1 }
        guard input.isReadyForMoreMediaData else { return false }
        let ok = adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(i) * dur.value, timescale: dur.timescale))
        if !ok, let e = writer?.error { error = e.localizedDescription }
        return ok
    }
    func finish(_ done: @escaping (Bool, String) -> Void) {
        guard let w = writer, let i = input else { done(false, "no writer"); return }
        i.markAsFinished()
        w.finishWriting {
            let ok = w.status == .completed
            done(ok, w.error?.localizedDescription ?? "")
        }
        writer = nil; input = nil; adaptor = nil; lastPB = nil
    }
    func cancel() {
        writer?.cancelWriting(); writer = nil; input = nil; adaptor = nil; lastPB = nil
        try? FileManager.default.removeItem(at: url)
    }
}
