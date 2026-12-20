// Gang.swift: the GANG screen (v15, 20.12.2026). Marko: "A new feature for VJ which is so called a gang view ... if you have two videos
// each on one screen, when you press gang they play together frame accurate ... I want to have source / record kind of view same as
// in DaVinci Resolve or Avid Media Composer, and in my source goes my edited music video, and when I press play our VJ is listening to
// the sound, and in the record viewer, the visualization, I am recording ... the clip on hard disk which is in total sync with the
// source video ... and then I have the clean output. I can compose later as I like."
// Words as in Avid Media Composer: the SOURCE monitor (left) and the RECORD monitor (right); the GANG button sits on the Source side
// and links the two; MARK IN / MARK OUT; the time code above each monitor.
//   SOURCE  his edited music video (any file AVFoundation plays): play / pause, frame steps, scrub, its own time code, IN / OUT
//   RECORD  the stage itself (the clean VJ output: only the chosen layers, never a control)
//   GANG    the stage is drawn ONCE PER SOURCE FRAME, from the source's own sound (decoded in the app, 48 kHz, never through a cable):
//           frame N gets the 1024 samples that end at N's time, butterchurn's clock moves by whole source frames. REC then records
//           on that clock (VideoRec.swift): file frame k = source frame IN + k, at the source's frame rate, exactly IN to OUT, the
//           time code of the source at IN, "<source> take N". Beside it: "<take>.events.json" (every knob move, visualization
//           change, transition change and layer switch with its frame) and "<take>.wav" (the source's sound the take heard).
//   RENDER CLEAN TAKE (CleanRender.swift): the same take drawn again offline from the event list, frame by frame: the same frame
//           count, no repeated frame.
import Foundation
import AVFoundation
import AVKit
import CoreMedia
import SwiftUI
import AppKit
import UniformTypeIdentifiers

final class Gang: ObservableObject {
    static let shared = Gang()
    /// the source's sound rate: its own (PCM is read raw, never resampled), so the take's wav holds exactly the samples heard
    private(set) var rate = 48000

    @Published var screen = false { didSet { if screen { Warm.shared.begin() } else { ganged = false } } }
    @Published var ganged = false { didSet { lastN = -1; Transition.shared.push(); retick() } }
    @Published private(set) var url: URL?
    @Published private(set) var name = ""
    @Published private(set) var fpsNum = 25
    @Published private(set) var fpsDen = 1
    @Published private(set) var frameCount = 0
    @Published private(set) var size = ""
    @Published private(set) var tcStart = StartTimecode(frames: 0, quanta: 25, dropFrame: false)
    @Published private(set) var hasTC = false
    @Published var inF = 0
    @Published var outF = 0
    @Published private(set) var frame = 0
    @Published private(set) var playing = false
    @Published private(set) var audioReady = false
    @Published private(set) var note = ""

    let player = AVPlayer()
    private var pcm: [Int16] = []                          // interleaved stereo at `rate`, from the source's time 0
    private var timeObs: Any?
    private var endObs: NSObjectProtocol?
    private var lastN = -1                                 // the last source frame drawn while ganged and playing

    private init() {
        player.automaticallyWaitsToMinimizeStalling = false
        timeObs = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 50), queue: .main) { [weak self] _ in self?.observe() }
    }

    var fps: Double { Double(fpsNum) / Double(max(1, fpsDen)) }
    var frameDur: CMTime { CMTime(value: CMTimeValue(fpsDen), timescale: CMTimeScale(fpsNum)) }
    var fpsText: String { fpsDen == 1 ? "\(fpsNum)" : String(format: "%.3f", fps) }
    /// REC records ganged: the screen is open, GANG is on and a source is loaded
    var armed: Bool { screen && ganged && url != nil && frameCount > 0 }
    /// the frame a change made now is drawn first in
    var nextFrame: Int { (lastN >= 0 ? lastN : frame) + 1 }
    func timecode(at n: Int) -> StartTimecode {
        var t = tcStart
        let day = tcStart.dropFrame ? Int((fps * 86400).rounded(.down)) : tcStart.quanta * 86400
        t.frames = Int32((Int(tcStart.frames) + n) % max(1, day))
        return t
    }
    func tcText(_ n: Int) -> String { timecode(at: n).text }

    // MARK: the source
    func openPanel() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.movie, .video, .quickTimeMovie, .mpeg4Movie]
        p.allowsMultipleSelection = false
        p.message = "The SOURCE: your edited music video"
        if p.runModal() == .OK, let u = p.url { open(u) }
    }
    func open(_ u: URL) {
        guard !VideoRec.shared.recording else { note = "stop the recording first"; return }
        pause()
        audioReady = false; pcm = []; note = "reading the source"
        let asset = AVURLAsset(url: u, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        Task { @MainActor in
            do {
                guard let v = try await asset.loadTracks(withMediaType: .video).first else { self.note = "no picture in this file"; return }
                let (nfr, range, nat, minDur) = try await v.load(.nominalFrameRate, .timeRange, .naturalSize, .minFrameDuration)
                // the frame rate as a fraction: whole rates n/1, the NTSC rates n*1000/1001, else the track's own frame duration
                let f = Double(nfr)
                var num = 25, den = 1
                if abs(f - f.rounded()) < 0.01, f >= 1 { num = Int(f.rounded()) }
                else if abs(f * 1.001 - (f * 1.001).rounded()) < 0.01 { num = Int((f * 1.001).rounded()) * 1000; den = 1001 }
                else if minDur.isNumeric, minDur.value > 0 { num = Int(minDur.timescale); den = Int(minDur.value) }
                self.fpsNum = num; self.fpsDen = den
                self.frameCount = max(1, Int((range.duration.seconds * Double(num) / Double(den)).rounded()))
                self.size = "\(Int(abs(nat.width)))x\(Int(abs(nat.height)))"
                self.url = u
                self.name = u.deletingPathExtension().lastPathComponent
                self.inF = 0; self.outF = self.frameCount; self.frame = 0; self.lastN = -1
                // the source's own time code (its first tmcd sample), else 00:00:00:00
                self.hasTC = false
                self.tcStart = StartTimecode(frames: 0, quanta: Int(self.fps.rounded()), dropFrame: false)
                // the readers get their OWN asset: a reader on the player's asset held its lock while CoreAudio was slow to answer,
                // and the main thread froze reading the player's time (v15, first build)
                let rasset = AVURLAsset(url: u)
                if let t = try await rasset.loadTracks(withMediaType: .timecode).first, let tc = Gang.readTimecode(rasset, t) {
                    self.tcStart = tc; self.hasTC = true
                }
                // the monitor plays a PICTURE-ONLY copy of the source: an AVPlayer with a sound track opens a CoreAudio output, and
                // with CoreAudio not answering (20.12.2026) that froze the app. The sound he hears: feedSound(), through VJ's own output.
                let comp = AVMutableComposition()
                if let ct = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
                    try ct.insertTimeRange(range, of: v, at: range.start)
                    ct.preferredTransform = try await v.load(.preferredTransform)
                }
                self.player.replaceCurrentItem(with: AVPlayerItem(asset: comp))
                if let e = self.endObs { NotificationCenter.default.removeObserver(e) }
                self.endObs = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: self.player.currentItem, queue: .main) { [weak self] _ in
                    self?.playing = false; self?.lastN = -1; VideoRec.shared.gangEnded(); self?.retick()
                }
                self.seek(0)
                self.note = "reading the sound"
                let a = try await rasset.loadTracks(withMediaType: .audio).first
                let me = u
                DispatchQueue.global(qos: .userInitiated).async {
                    let (pcm, rate, err) = Gang.decode(rasset, a)
                    DispatchQueue.main.async {
                        guard self.url == me else { return }
                        self.pcm = pcm; self.rate = rate; self.audioReady = true
                        self.note = err ?? ""
                    }
                }
            } catch { self.note = "the source could not be read: \(error.localizedDescription)" }
        }
    }
    private static func readTimecode(_ asset: AVAsset, _ t: AVAssetTrack) -> StartTimecode? {
        guard let r = try? AVAssetReader(asset: asset) else { return nil }
        let o = AVAssetReaderTrackOutput(track: t, outputSettings: nil)
        guard r.canAdd(o) else { return nil }
        r.add(o)
        guard r.startReading() else { return nil }
        defer { r.cancelReading() }
        // the first buffer can be an empty marker (0 samples, no data): the time code is in the first one that holds a sample
        var found: (CMBlockBuffer, CMFormatDescription)?
        for _ in 0..<8 {
            guard let sb = o.copyNextSampleBuffer() else { break }
            if CMSampleBufferGetNumSamples(sb) > 0, let bb = CMSampleBufferGetDataBuffer(sb), let fd = CMSampleBufferGetFormatDescription(sb) { found = (bb, fd); break }
        }
        guard let fnd = found else { return nil }
        let bb = fnd.0, fd = fnd.1
        let type = CMFormatDescriptionGetMediaSubType(fd)
        let quanta = Int(CMTimeCodeFormatDescriptionGetFrameQuanta(fd))
        let drop = (CMTimeCodeFormatDescriptionGetTimeCodeFlags(fd) & kCMTimeCodeFlag_DropFrame) != 0
        var frames: Int32 = 0
        if type == kCMTimeCodeFormatType_TimeCode32 {
            var be: Int32 = 0
            CMBlockBufferCopyDataBytes(bb, atOffset: 0, dataLength: 4, destination: &be)
            frames = Int32(bigEndian: be)
        } else if type == kCMTimeCodeFormatType_TimeCode64 {
            var be: Int64 = 0
            CMBlockBufferCopyDataBytes(bb, atOffset: 0, dataLength: 8, destination: &be)
            frames = Int32(truncatingIfNeeded: Int64(bigEndian: be))
        } else { return nil }
        return StartTimecode(frames: frames, quanta: max(1, quanta), dropFrame: drop)
    }
    /// the whole sound track as int16 stereo at the source's own rate (the same numbers go into the take's wav, so the clean take
    /// hears the same). PCM (a ProRes or Resolve master) is read RAW: no decoder, instant (20 s in 0.1 s, measured). Compressed sound
    /// (AAC) goes through AVFoundation's decoder at its own rate (that path asks CoreAudio about the devices: 4.7 s on this Mac).
    private static func decode(_ asset: AVAsset, _ track: AVAssetTrack?) -> ([Int16], Int, String?) {
        guard let track else { return ([], 48000, "this source has no sound: the visualization hears silence") }
        var asbd: AudioStreamBasicDescription?
        if let fd = (track.formatDescriptions as? [CMFormatDescription])?.first, let p = CMAudioFormatDescriptionGetStreamBasicDescription(fd) { asbd = p.pointee }
        let raw = asbd.map { $0.mFormatID == kAudioFormatLinearPCM } ?? false
        guard let r = try? AVAssetReader(asset: asset) else { return ([], 48000, "the sound could not be read") }
        let settings: [String: Any]? = raw ? nil : [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
                                                    AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
        let o = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        guard r.canAdd(o) else { return ([], 48000, "the sound could not be read") }
        r.add(o)
        guard r.startReading() else { return ([], 48000, "the sound could not be read") }
        var out: [Int16] = []
        var rate = Int(asbd?.mSampleRate ?? 48000)
        var bytes = [UInt8]()
        while let sb = o.copyNextSampleBuffer() {
            guard let bb = CMSampleBufferGetDataBuffer(sb), let fd = CMSampleBufferGetFormatDescription(sb),
                  let ap = CMAudioFormatDescriptionGetStreamBasicDescription(fd) else { continue }
            let f = ap.pointee
            rate = Int(f.mSampleRate)
            let len = CMBlockBufferGetDataLength(bb)
            if bytes.count < len { bytes = [UInt8](repeating: 0, count: len) }
            _ = bytes.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(bb, atOffset: 0, dataLength: len, destination: $0.baseAddress!) }
            let ch = Int(max(1, f.mChannelsPerFrame)), bpf = Int(f.mBytesPerFrame), bits = Int(f.mBitsPerChannel)
            let isFloat = f.mFormatFlags & kAudioFormatFlagIsFloat != 0, big = f.mFormatFlags & kAudioFormatFlagIsBigEndian != 0
            guard bpf > 0, f.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0 else { continue }
            let bps = bpf / ch, frames = len / bpf
            out.reserveCapacity(out.count + frames * 2)
            func sample(_ at: Int) -> Int16 {
                var v: UInt64 = 0
                for k in 0..<bps { v |= UInt64(bytes[at + (big ? k : bps - 1 - k)]) << UInt64(8 * (bps - 1 - k)) }   // big-endian order
                if isFloat {
                    let x: Double = bps == 8 ? Double(bitPattern: v) : Double(Float(bitPattern: UInt32(truncatingIfNeeded: v)))
                    return Int16(max(-32768, min(32767, (x * 32767).rounded())))
                }
                let top = Int64(bitPattern: v << UInt64(64 - 8 * bps)) >> 48              // signed, the top 16 bits
                return Int16(truncatingIfNeeded: bits == 8 ? top : top)
            }
            for i in 0..<frames {
                let at = i * bpf
                let l = sample(at), rr = ch > 1 ? sample(at + bps) : l
                out.append(l); out.append(rr)
            }
        }
        return (out, rate, r.status == .failed ? "the sound stopped early: \(r.error?.localizedDescription ?? "")" : nil)
    }

    // MARK: transport
    func frameNow() -> Int {
        let t = player.currentTime()
        guard t.isNumeric, frameCount > 0 else { return frame }
        let n = Int((t.seconds * fps + 1e-6).rounded(.down))
        return max(0, min(frameCount - 1, n))
    }
    private func time(_ n: Int) -> CMTime { CMTime(value: CMTimeValue(n * fpsDen), timescale: CMTimeScale(fpsNum)) }
    func seek(_ n: Int, then: (() -> Void)? = nil) {
        guard url != nil else { return }
        let k = max(0, min(frameCount - 1, n))
        frame = k; lastN = -1
        player.seek(to: time(k), toleranceBefore: .zero, toleranceAfter: .zero) { _ in DispatchQueue.main.async { then?() } }
    }
    func step(_ d: Int) { guard !VideoRec.shared.recording else { return }; pause(); seek(frame + d) }
    func play() {
        guard url != nil else { return }
        if frame >= frameCount - 1 { seek(0) }
        lastN = -1; outPos = -1
        Audio.shared.gangOut = true
        player.play(); playing = true
        retick()
    }
    func pause() {
        player.pause(); playing = false; lastN = -1
        Audio.shared.gangOut = false
        retick()
    }
    func togglePlay() { if playing { if VideoRec.shared.recording { VideoRec.shared.stop() } else { pause() } } else { play() } }
    /// REC in gang: from the pre-roll before IN, playing
    func rollForTake(from n: Int) { pause(); seek(n) { [weak self] in self?.play() } }
    /// the stage's tick rate: three a source frame while ganged and playing (each frame is caught), 60 otherwise
    private func retick() {
        if ganged && playing { Stage.shared.setTickRate(min(120, Int((fps * 3).rounded()))) }
        else if !(VideoRec.shared.recording && !VideoRec.shared.ganged) { Stage.shared.setTickRate(60) }
    }
    private func observe() {
        guard url != nil else { return }
        frame = frameNow()
        feedSound()
        if playing && player.rate == 0 && player.currentItem?.status == .readyToPlay && frame >= frameCount - 1 {
            playing = false; lastN = -1; VideoRec.shared.gangEnded(); retick()
        }
    }
    /// the source's sound to VJ's pass-through output, at the player's clock, 60 ms ahead (the output's own delay), resampled to the
    /// output's rate. Only what he hears: the visualization takes each frame's samples straight from `pcm` (scope).
    private var outPos = -1
    private func feedSound() {
        guard playing, audioReady, !pcm.isEmpty else { return }
        let t = player.currentTime()
        guard t.isNumeric else { return }
        let lead = rate * 6 / 100
        let want = Int(t.seconds * Double(rate)) + lead
        if outPos < 0 || abs(want - outPos) > rate / 2 { outPos = max(0, want - lead) }     // a start, a seek or a stall
        guard want > outPos else { return }
        let n = min(want - outPos, rate / 4)
        let ratio = Double(rate) / max(1000, Audio.shared.rate)
        let m = Int(Double(n) / ratio)
        guard m > 0 else { return }
        var L = [Float](repeating: 0, count: m), R = [Float](repeating: 0, count: m)
        let total = pcm.count / 2
        pcm.withUnsafeBufferPointer { p in
            for i in 0..<m {
                let x = Double(outPos) + Double(i) * ratio
                let k = Int(x), fr = Float(x - Double(k))
                guard k + 1 < total else { break }
                L[i] = (Float(p[2 * k]) * (1 - fr) + Float(p[2 * k + 2]) * fr) / 32768
                R[i] = (Float(p[2 * k + 1]) * (1 - fr) + Float(p[2 * k + 3]) * fr) / 32768
            }
        }
        L.withUnsafeBufferPointer { a in R.withUnsafeBufferPointer { b in Audio.shared.playOut(a.baseAddress!, b.baseAddress!, m) } }
        outPos += n
    }
    func markIn() { guard !VideoRec.shared.recording else { return }; inF = min(frame, max(0, outF - 1)) }
    func markOut() { guard !VideoRec.shared.recording else { return }; outF = max(frame + 1, inF + 1) }
    func clearMarks() { guard !VideoRec.shared.recording else { return }; inF = 0; outF = frameCount }

    // MARK: the stage's clock
    struct Tick { let skip: Bool; let l: String; let r: String; let cap: Int; let rf: Double; let el: Double }
    /// Stage.tick: nil = not ganged (the stage hears the sound in, on its own clock). Ganged and playing: one drawing per source
    /// frame (skip = the source has not moved since the last one), with that frame's sound, butterchurn's clock moved by whole frames.
    func stageTick() -> Tick? {
        guard armed else { return nil }
        let n = frameNow()
        if playing {
            if n == lastN { return Tick(skip: true, l: "", r: "", cap: -1, rf: -1, el: -1) }
            let el = lastN >= 0 && n > lastN ? Double(n - lastN) / fps : 1 / fps
            lastN = n
            let cap = VideoRec.shared.gangDue(n)
            let (l, r) = scope(n)
            return Tick(skip: false, l: l, r: r, cap: cap, rf: Double(n - inF), el: el)
        }
        let (l, r) = scope(n)                           // paused: the picture goes on moving over the sound of this frame
        return Tick(skip: false, l: l, r: r, cap: -1, rf: -1, el: -1)
    }
    /// the sample where source frame n's sound ends (the same formula as web/take_render.html's gang mode)
    func sampleEnd(_ n: Int) -> Int { Int(Int64(n) * Int64(fpsDen) * Int64(rate) / Int64(max(1, fpsNum))) }
    /// the 1024 samples ending at frame n as butterchurn's time bytes (128 = silence), hex; byte = round(s/32768 * gain * 128 + 128),
    /// exactly as the offline page computes it from the take's wav
    func scope(_ n: Int) -> (String, String) {
        let g = Audio.shared.gain
        let end = sampleEnd(n), total = pcm.count / 2
        let digits = Array("0123456789abcdef".utf8)
        var lo = [UInt8](repeating: 0, count: 2048), ro = [UInt8](repeating: 0, count: 2048)
        pcm.withUnsafeBufferPointer { p in
            for i in 0..<1024 {
                let s = end - 1024 + i
                var lb = 128, rb = 128
                if s >= 0 && s < total {
                    let l = Double(p[2 * s]) / 32768, r = Double(p[2 * s + 1]) / 32768
                    lb = Int(max(0, min(255, (l * g * 128 + 128 + 0.5).rounded(.down))))
                    rb = Int(max(0, min(255, (r * g * 128 + 128 + 0.5).rounded(.down))))
                }
                lo[i * 2] = digits[lb >> 4]; lo[i * 2 + 1] = digits[lb & 15]
                ro[i * 2] = digits[rb >> 4]; ro[i * 2 + 1] = digits[rb & 15]
            }
        }
        return (String(decoding: lo, as: UTF8.self), String(decoding: ro, as: UTF8.self))
    }

    // MARK: the take's files
    static var nonrepeatable: [String] {
        guard let u = Bundle.main.resourceURL?.appendingPathComponent("web/nonrepeatable_presets.json"), let d = try? Data(contentsOf: u),
              let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let ps = j["presets"] as? [[String: Any]] else { return [] }
        return ps.compactMap { $0["name"] as? String }
    }
    /// "<take>.wav" (the source's sound from the pre-roll to OUT) and "<take>.events.json" (frame + what), beside "<take>.mov"
    func writeTake(base: String, frames: Int, repeats: [Int], events: [[String: Any]], start: [String: Any], size: String, codec: String, key: Bool) -> String? {
        let inN = (start["in"] as? Int) ?? inF, pre = (start["preroll"] as? Int) ?? 0
        let ws = max(0, sampleEnd(inN - pre) - 1024), we = min(pcm.count / 2, sampleEnd(inN + frames))
        var wav = Recorder.header(rate: Double(rate), frames: Int64(max(0, we - ws)))
        if we > ws { pcm.withUnsafeBytes { raw in if let b = raw.baseAddress { wav.append(Data(bytes: b.advanced(by: ws * 4), count: (we - ws) * 4)) } } }
        let wavName = (base as NSString).lastPathComponent + ".wav"
        do { try wav.write(to: URL(fileURLWithPath: base + ".wav")) } catch { return "the wav: \(error.localizedDescription)" }
        let ps = VJ.shared.hooked.map { ["key": $0.key, "var": $0.v, "kind": $0.kind, "lo": $0.lo, "hi": $0.hi] as [String: Any] }
        let used = Set(events.filter { $0["ev"] as? String == "preset" }.compactMap { $0["name"] as? String })
        let nr = Gang.nonrepeatable.filter { used.contains($0) }
        let take: [String: Any] = [
            "format": "vjmantra-gang-1", "app": APP_NAME, "version": VERSION,
            "clip": (base as NSString).lastPathComponent + ".mov", "source": (start["source"] as? String) ?? (url?.path ?? ""), "source_name": name,
            "fps_num": fpsNum, "fps_den": fpsDen, "rate": rate, "wav": wavName, "wav_start_sample": ws,
            "in": inN, "out": inN + frames, "frames": frames, "preroll": pre,
            "start_tc": tcText(inN), "source_start_tc": tcStart.text, "source_has_tc": hasTC,
            "start_tc_frames": Int(timecode(at: inN).frames), "tc_quanta": tcStart.quanta, "tc_drop": tcStart.dropFrame,
            "size": size, "codec": codec, "alpha": codec == "prores4444", "key": key,
            "gain": events.first { $0["ev"] as? String == "gain" }?["v"] ?? Audio.shared.gain,
            "repeated": repeats.count, "repeated_frames": repeats,
            "nonrepeatable_presets_used": nr,
            "note": "f = the take's frame a change is first drawn in (frame 0 = the source's IN; negative = the pre-roll). The clean take (RENDER CLEAN TAKE, or VJ_MANTRA_PRIVATE tools/take_render.py gang) draws these again frame by frame." + (nr.isEmpty ? "" : " Presets listed in nonrepeatable_presets_used never draw the same twice: their clean take differs from the live one."),
            "params": ps, "events": events]
        guard let d = try? JSONSerialization.data(withJSONObject: take, options: [.sortedKeys, .prettyPrinted]) else { return "the event list could not be made" }
        do { try d.write(to: URL(fileURLWithPath: base + ".events.json")) } catch { return error.localizedDescription }
        return nil
    }

    // MARK: the API: GET /gang, POST /gang {screen?, ganged?, open?: path, in?, out?, seek?, play?: bool, step?}
    var json: [String: Any] {
        ["screen": screen, "ganged": ganged, "armed": armed, "source": url?.path ?? "", "name": name, "fps_num": fpsNum, "fps_den": fpsDen,
         "frames": frameCount, "size": size, "start_tc": tcStart.text, "has_tc": hasTC, "in": inF, "out": outF, "in_tc": tcText(inF), "out_tc": tcText(outF),
         "frame": frame, "tc": tcText(frame), "playing": playing, "sound_ready": audioReady, "note": note,
         "warm": Warm.shared.json, "clean": CleanRender.shared.json]
    }
    func route(_ b: [String: Any]) -> [String: Any] {
        if let s = b["screen"] as? Bool { screen = s }
        if let p = b["open"] as? String { screen = true; open(URL(fileURLWithPath: (p as NSString).expandingTildeInPath)) }
        if let g = b["ganged"] as? Bool { ganged = g }
        if !VideoRec.shared.recording {
            if let i = (b["in"] as? NSNumber)?.intValue { inF = max(0, min(frameCount - 1, i)); if outF <= inF { outF = min(frameCount, inF + 1) } }
            if let o = (b["out"] as? NSNumber)?.intValue { outF = max(inF + 1, min(frameCount, o)) }
            if let s = (b["seek"] as? NSNumber)?.intValue { pause(); seek(s) }
            if let s = (b["step"] as? NSNumber)?.intValue { step(s) }
        }
        if let p = b["play"] as? Bool { if p { play() } else { pause() } }
        if let w = b["warm"] as? Bool, w { Warm.shared.begin() }
        var j = json; j["ok"] = true
        return j
    }
}

// MARK: the GANG screen
private let gangGreen = Color(red: 0x33 / 255.0, green: 0xD1 / 255.0, blue: 0x7A / 255.0)

struct GangButton: View {
    @ObservedObject var g = Gang.shared
    var body: some View {
        Button { Act.run("gang.screen") } label: {
            Text("GANG").font(.system(size: 12, weight: .heavy)).frame(width: 52, height: 22)
                .background(g.screen ? gangGreen : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(g.screen ? Color.clear : Color.white, lineWidth: 1))
                .foregroundStyle(g.screen ? Color.black : Color.white)
        }.buttonStyle(.plain)
            .help("The GANG screen: SOURCE (your edited video) | RECORD (the visualization); GANG locks them frame for frame")
    }
}

struct SourceMonitor: NSViewRepresentable {
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .none
        v.videoGravity = .resizeAspect
        v.player = Gang.shared.player
        return v
    }
    func updateNSView(_ v: AVPlayerView, context: Context) {}
}

struct GangScreen: View {
    @ObservedObject var g = Gang.shared
    @ObservedObject var rec = VideoRec.shared
    @ObservedObject var clean = CleanRender.shared
    @ObservedObject var warm = Warm.shared
    @State private var err = ""
    var body: some View {
        let busy = rec.recording || rec.finishing
        VStack(spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                monitor("SOURCE", g.url == nil ? "no source: OPEN your edited video" : g.name, g.url == nil ? "" : g.tcText(g.frame)) {
                    ZStack {
                        Color.black
                        if g.url != nil { SourceMonitor() } else {
                            Button("OPEN SOURCE…") { g.openPanel() }.buttonStyle(.plain).font(.system(size: 14, weight: .heavy))
                                .padding(.horizontal, 14).frame(height: 34).background(Color.white, in: RoundedRectangle(cornerRadius: 6)).foregroundStyle(Color.black)
                        }
                    }
                }
                monitor("RECORD", rec.recording ? (rec.ganged ? "REC \(rec.startTC)" : "REC") : "the clean VJ output", recTC) {
                    ZStack { Color.black; StageHost() }
                        .overlay(RoundedRectangle(cornerRadius: 2).stroke(rec.recording ? Color(red: 1, green: 0.23, blue: 0.19) : Color.clear, lineWidth: 3))
                }
            }
            // the scrub bar under both monitors
            if g.url != nil {
                Slider(value: Binding(get: { Double(g.frame) }, set: { g.seek(Int($0)) }), in: 0...Double(max(1, g.frameCount - 1)))
                    .disabled(busy)
                    .overlay(alignment: .leading) { marks }
            }
            HStack(spacing: 8) {
                small("OPEN…", busy) { g.openPanel() }
                small("◀︎◀︎", busy || g.url == nil) { g.pause(); g.seek(g.inF) }
                small("◀︎ 1", busy || g.url == nil) { g.step(-1) }
                Button { Act.run("gang.play") } label: {
                    Text(g.playing ? "PAUSE" : "PLAY").font(.system(size: 13, weight: .heavy)).frame(width: 70, height: 28)
                        .background(g.playing ? gangGreen : Color.white, in: RoundedRectangle(cornerRadius: 5)).foregroundStyle(Color.black)
                }.buttonStyle(.plain).disabled(g.url == nil)
                small("1 ▶︎", busy || g.url == nil) { g.step(1) }
                Divider().frame(height: 22)
                small("MARK IN", busy || g.url == nil) { Act.run("gang.mark_in") }
                small("MARK OUT", busy || g.url == nil) { Act.run("gang.mark_out") }
                small("CLEAR", busy || g.url == nil) { Act.run("gang.clear_marks") }
                VStack(alignment: .leading, spacing: 1) {
                    Text("IN \(g.tcText(g.inF))   OUT \(g.tcText(g.outF))").font(.system(size: 11, weight: .semibold).monospacedDigit())
                    Text("\(g.outF - g.inF) frames at \(g.fpsText) fps\(g.hasTC ? "" : " · no time code in the source: 00:00:00:00")")
                        .font(.system(size: 10).monospacedDigit()).foregroundStyle(.white.opacity(0.6))
                }.foregroundStyle(.white)
                Spacer()
                Button { Act.run("gang.ganged") } label: {
                    Text("GANG").font(.system(size: 14, weight: .heavy)).frame(width: 74, height: 30)
                        .background(g.ganged ? gangGreen : Color.white, in: RoundedRectangle(cornerRadius: 6)).foregroundStyle(Color.black)
                }.buttonStyle(.plain).disabled(busy || g.url == nil)
                    .help("GANG: the visualization hears the source's own sound and is drawn once per source frame; REC records on the source's frames")
                Button { err = Act.run("rec.toggle") as? String ?? "" } label: {
                    Text(rec.recording ? (rec.finishing ? "SAVING" : "STOP") : "REC").font(.system(size: 14, weight: .heavy)).frame(width: 74, height: 30)
                        .background(rec.recording ? Color(red: 1, green: 0.23, blue: 0.19) : Color.white, in: RoundedRectangle(cornerRadius: 6))
                        .foregroundStyle(rec.recording ? Color.white : Color.black)
                }.buttonStyle(.plain).disabled(rec.finishing || (!g.armed && !rec.recording))
                    .help("REC from IN to OUT on the source's frames (GANG on). The format and layers: the REC panel in the top bar.")
            }
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    if rec.ganged || !rec.lastTake.isEmpty {
                        Text(rec.recording ? "frames \(rec.written) of \(rec.gangFrames)   repeated \(rec.dropped)"
                             : "last take: \(((rec.lastTake as NSString).lastPathComponent as NSString).replacingOccurrences(of: ".events.json", with: ""))")
                            .font(.system(size: 11).monospacedDigit()).foregroundStyle(rec.dropped > 0 && rec.recording ? Color.orange : Color.white.opacity(0.8))
                    }
                    let msg = !err.isEmpty ? err : (!g.note.isEmpty ? g.note : rec.note)
                    if !msg.isEmpty { Text(msg).font(.system(size: 11)).foregroundStyle(msg.hasPrefix("saved") ? gangGreen : Color.orange).lineLimit(2) }
                    Text(warm.line).font(.system(size: 10)).foregroundStyle(.white.opacity(0.55))
                }
                Spacer()
                if !clean.line.isEmpty { Text(clean.line).font(.system(size: 11).monospacedDigit()).foregroundStyle(clean.failed ? Color.orange : Color.white.opacity(0.85)).lineLimit(2) }
                Button { err = Act.run("clean.toggle") as? String ?? "" } label: {
                    Text(clean.running ? "STOP RENDER" : "RENDER CLEAN TAKE").font(.system(size: 12, weight: .heavy)).padding(.horizontal, 12).frame(height: 28)
                        .background(clean.running ? gangGreen : Color.white, in: RoundedRectangle(cornerRadius: 5)).foregroundStyle(Color.black)
                }.buttonStyle(.plain).disabled(busy || rec.lastTake.isEmpty)
                    .help("The last take drawn again from its event list, frame by frame: the same frames, none repeated (\"<take> clean.mov\")")
                if !rec.lastTake.isEmpty {
                    Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: rec.lastTake)]) }.disabled(busy)
                }
            }
        }
        .padding(12)
        .solidPanel()
        .padding(.horizontal, 12).padding(.bottom, 12)
    }
    private var recTC: String {
        if rec.recording && rec.ganged { return g.tcText(g.frame) }
        return g.ganged && g.url != nil ? g.tcText(g.frame) : ""
    }
    private var marks: some View {
        GeometryReader { geo in
            let w = geo.size.width, n = Double(max(1, g.frameCount - 1))
            Rectangle().fill(gangGreen.opacity(0.35))
                .frame(width: max(2, w * Double(g.outF - 1 - g.inF) / n), height: 4)
                .offset(x: w * Double(g.inF) / n, y: geo.size.height / 2 + 7)
        }.allowsHitTesting(false)
    }
    private func monitor<C: View>(_ title: String, _ sub: String, _ tc: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.system(size: 12, weight: .heavy)).tracking(1).foregroundStyle(.white)
                Text(sub).font(.system(size: 11)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                Spacer()
                Text(tc).font(.system(size: 15, weight: .bold).monospacedDigit()).foregroundStyle(.white)
            }
            c().aspectRatio(16 / 9, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 2))
        }.frame(maxWidth: .infinity)
    }
    private func small(_ t: String, _ off: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(t).font(.system(size: 11, weight: .bold)).padding(.horizontal, 8).frame(height: 24)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white.opacity(0.7), lineWidth: 1)).foregroundStyle(.white)
        }.buttonStyle(.plain).disabled(off).opacity(off ? 0.4 : 1)
    }
}
