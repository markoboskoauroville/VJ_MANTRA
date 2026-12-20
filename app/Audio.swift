// Audio.swift: the sound in, the sound through (VJ2, 19.12.2026). Marko: "My application has audio in through BlackHole and audio
// out through anything, so I can pass-through audio."
// IN: any input device (BlackHole first when it is there), or one app's own sound through a CoreAudio process tap (ProcTap.swift,
// copied from MANTRA_SOUND_RECORDER). OUT: the same sound to any output device (the device list as AAM's Outputs.swift), or none.
// Two engines, one per device, joined by a ring of one second; the output's mixer converts the rate. The last 1024 samples feed
// the stage (scopeHex) as butterchurn's time bytes.
import Foundation
import AVFoundation
import CoreAudio
import AudioToolbox
import AppKit

protocol AppSource: AnyObject {
    var running: Bool { get }
    var rate: Double { get }
    func start(bundle: String) async throws
    func stop()
}

struct AudioDev: Identifiable, Hashable { let id: AudioDeviceID; let uid: String; let name: String }

/// one second of stereo, written by the input's thread, read by the output's
final class StereoRing {
    private let cap: Int
    private var l: [Float], r: [Float]
    private var w = 0, rd = 0, count = 0
    private var lock = os_unfair_lock()
    init(_ cap: Int) { self.cap = cap; l = Array(repeating: 0, count: cap); r = Array(repeating: 0, count: cap) }
    func write(_ a: UnsafePointer<Float>, _ b: UnsafePointer<Float>, _ n: Int) {
        os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }
        for i in 0..<n { l[w] = a[i]; r[w] = b[i]; w = (w + 1) % cap }
        count += n
        if count > cap { rd = (rd + count - cap) % cap; count = cap }          // the oldest goes (drift, a slow reader)
    }
    func read(_ a: UnsafeMutablePointer<Float>, _ b: UnsafeMutablePointer<Float>, _ n: Int) {
        os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }
        // keep the delay short: more than 100 ms waiting = skip ahead
        if count > cap / 10 { let skip = count - cap / 20; rd = (rd + skip) % cap; count -= skip }
        for i in 0..<n {
            if count > 0 { a[i] = l[rd]; b[i] = r[rd]; rd = (rd + 1) % cap; count -= 1 } else { a[i] = 0; b[i] = 0 }
        }
    }
    func clear() { os_unfair_lock_lock(&lock); w = 0; rd = 0; count = 0; os_unfair_lock_unlock(&lock) }
}

final class Audio: ObservableObject {
    static let shared = Audio()
    /// "dev:<uid>" or "app:<bundle id>"
    @Published private(set) var source = ""
    @Published private(set) var output = ""            // output device uid, "" = none
    @Published var gain: Double = UserDefaults.standard.object(forKey: "gain") as? Double ?? 1 { didSet { UserDefaults.standard.set(gain, forKey: "gain"); Recorder.shared.log("gain", ["v": gain]) } }
    @Published var through: Double = UserDefaults.standard.object(forKey: "through") as? Double ?? 1 {
        didSet { UserDefaults.standard.set(through, forKey: "through"); outEngine?.mainMixerNode.outputVolume = Float(through) }
    }
    @Published private(set) var level: Double = 0
    @Published private(set) var problem = ""
    private var inEngine: AVAudioEngine?
    private var outEngine: AVAudioEngine?
    private var tap: ProcTap?
    private let ring = StereoRing(96000)
    private var scopeL = [Float](repeating: 0, count: 1024), scopeR = [Float](repeating: 0, count: 1024)
    private var scopeW = 0
    private var scopeLock = os_unfair_lock()
    private var peak: Float = 0
    private(set) var rate: Double = 48000

    // MARK: devices
    private static func addr(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    private static func string(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String {
        var a = addr(sel); var v: Unmanaged<CFString>?; var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &v) == noErr, let s = v else { return "" }
        return s.takeRetainedValue() as String
    }
    static func devices(input: Bool) -> [AudioDev] {
        var a = addr(kAudioHardwarePropertyDevices); var size: UInt32 = 0
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(sys, &a, 0, nil, &size, &ids) == noErr else { return [] }
        var out: [AudioDev] = []
        for d in ids {
            var sa = addr(kAudioDevicePropertyStreams, input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput); var ss: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(d, &sa, 0, nil, &ss) == noErr, ss > 0 else { continue }
            let uid = string(d, kAudioDevicePropertyDeviceUID), name = string(d, kAudioObjectPropertyName)
            if uid.isEmpty || uid.hasPrefix("mantra.") { continue }
            out.append(AudioDev(id: d, uid: uid, name: name.isEmpty ? uid : name))
        }
        return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    static func device(_ uid: String, input: Bool) -> AudioDev? { devices(input: input).first { $0.uid == uid } }
    /// the apps whose sound CoreAudio sees now (for the process tap)
    static func soundApps() -> [(String, String)] { RunningApps.soundApps() }
    var sourceName: String {
        if source.hasPrefix("dev:") { return Audio.device(String(source.dropFirst(4)), input: true)?.name ?? "input gone" }
        if source.hasPrefix("app:") { return String(source.dropFirst(4)) }
        return "no sound in"
    }

    // MARK: start
    func startSaved() {
        let d = UserDefaults.standard
        let src = d.string(forKey: "source") ?? Audio.devices(input: true).first { $0.name.lowercased().contains("blackhole") }.map { "dev:" + $0.uid } ?? ""
        setSource(src)
        var out = d.string(forKey: "output") ?? Audio.defaultOutputUID()
        // never straight back into the device the sound comes from (BlackHole in, BlackHole out = a loop)
        if src == "dev:" + out { out = "" }
        setOutput(out)
    }
    static func defaultOutputUID() -> String {
        var id = AudioObjectID(0); var sz = UInt32(MemoryLayout<AudioObjectID>.size)
        var a = addr(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &sz, &id)
        return string(id, kAudioDevicePropertyDeviceUID)
    }

    func setSource(_ s: String) {
        audioQ.async { self.stopIn() }                   // every engine change on one queue, in order
        source = s; problem = ""
        UserDefaults.standard.set(s, forKey: "source")
        let go = { [weak self] in
            guard let self else { return }
            if s.hasPrefix("dev:") { self.audioQ.async { self.startDevice(String(s.dropFirst(4))) } }
            else if s.hasPrefix("app:") { self.startTap(String(s.dropFirst(4))) }
        }
        // the input asks for the microphone first, never on the main thread (inputNode waits there for the answer: v1 hung)
        guard s.hasPrefix("dev:") else { go(); return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: go()
        case .notDetermined:
            say("asking for the microphone (sound in)")
            AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async { if ok { self.problem = ""; go() } else { self.say("microphone not allowed: System Settings > Privacy > Microphone") } } }
        default: say("microphone not allowed: System Settings > Privacy > Microphone")
        }
    }
    private let audioQ = DispatchQueue(label: "vj.audio", qos: .userInitiated)
    private func say(_ m: String) { if !m.isEmpty { vlog("sound", m) }; DispatchQueue.main.async { self.problem = m } }
    private func stopIn() {
        if let e = inEngine { e.inputNode.removeTap(onBus: 0); e.stop() }
        inEngine = nil
        tap?.stop(); tap = nil
        ring.clear()
    }
    private func startDevice(_ uid: String) {
        guard let dev = Audio.device(uid, input: true) else { say("input not found"); return }
        let e = AVAudioEngine()
        let inNode = e.inputNode
        guard let au = inNode.audioUnit else { say("no input unit"); return }
        var id = dev.id
        let st = AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        guard st == noErr else { say("the input would not open (\(st))"); return }
        // the device's own format, read AFTER the device is set (outputFormat still carried the old device's rate: v1 crashed with
        // "format.sampleRate == hwFormat.sampleRate" on BlackHole 16ch)
        let fmt = inNode.inputFormat(forBus: 0)
        guard fmt.sampleRate > 0, fmt.channelCount > 0 else { say("the input has no format (microphone permission?)"); return }
        let r0 = fmt.sampleRate
        rate = r0
        inNode.installTap(onBus: 0, bufferSize: 512, format: fmt) { [weak self] buf, _ in
            guard let self, let ch = buf.floatChannelData else { return }
            let n = Int(buf.frameLength)
            self.take(ch[0], buf.format.channelCount > 1 ? ch[1] : ch[0], n)
        }
        do { try e.start(); inEngine = e } catch { say("the input would not start: \(error.localizedDescription)") }
        restartOut()
    }
    private func startTap(_ bundle: String) {
        let t = ProcTap { [weak self] l, r, n in self?.take(l, r, n) }
        tap = t
        Task {
            do { try await t.start(bundle: bundle); self.audioQ.async { self.rate = t.rate; self.restartOut() } }
            catch { await MainActor.run { self.problem = error.localizedDescription } }
        }
    }
    /// the input's thread: into the ring (for the output) and the scope (for the stage)
    private func take(_ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>, _ n: Int) {
        if !gangOut { ring.write(l, r, n) }              // v15: while the GANG source plays, the output plays the source's sound
        Recorder.shared.feed(l, r, n)                    // VJ4: the take's sound (raw, before the gain)
        Ear.shared.feed(l, r, n, rate: rate)             // v17: the ear (note, chord, key) hears what the visuals hear
        os_unfair_lock_lock(&scopeLock)
        var p: Float = 0
        for i in 0..<n { scopeL[scopeW] = l[i]; scopeR[scopeW] = r[i]; scopeW = (scopeW + 1) & 1023; p = max(p, abs(l[i]), abs(r[i])) }
        peak = max(peak * 0.9, p)
        os_unfair_lock_unlock(&scopeLock)
    }
    /// v15 GANG: the source's own sound goes to the pass-through output instead of the input (the source's player has no sound
    /// track: it never opens a CoreAudio output of its own, so a CoreAudio that does not answer cannot freeze it)
    var gangOut = false { didSet { if gangOut != oldValue { ring.clear() } } }
    func playOut(_ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>, _ n: Int) { ring.write(l, r, n) }
    /// v18: his instrument's sound (MY PLAYING FEEDS THE VISUALS): resampled to the input's rate, into its own ring of 1024 that
    /// scopeHex adds to the input's, and into the ear. Gone after half a second without it.
    private var mineScope = [Float](repeating: 0, count: 1024)
    private var mineW = 0
    private var mineAt = 0.0
    func mixMine(_ x: UnsafePointer<Float>, _ n: Int, rate src: Double, gain: Float) {
        let to = rate > 0 ? rate : 48000
        let m = max(1, Int(Double(n) * to / src))
        var y = [Float](repeating: 0, count: m)
        for i in 0..<m {
            let p = Double(i) * src / to, k = Int(p), f = Float(p - Double(k))
            let a = x[min(k, n - 1)], b = x[min(k + 1, n - 1)]
            y[i] = (a + (b - a) * f) * gain
        }
        os_unfair_lock_lock(&scopeLock)
        for v in y { mineScope[mineW] = v; mineW = (mineW + 1) & 1023 }
        mineAt = CACurrentMediaTime()
        os_unfair_lock_unlock(&scopeLock)
        Ear.shared.feedMine(y)
    }
    /// the last 1024 samples as butterchurn's time bytes (128 = silence), hex, oldest first
    func scopeHex() -> (String, String) {
        let g = Float(gain)
        os_unfair_lock_lock(&scopeLock)
        var l = scopeL, r = scopeR
        let w = scopeW, p = peak
        peak *= 0.8
        if CACurrentMediaTime() - mineAt < 0.5 {                // v18: his instrument in what the visuals hear, aligned newest to newest
            for i in 0..<1024 { let v = mineScope[(mineW - 1024 + i) & 1023]; let k = (w + i) & 1023; l[k] += v; r[k] += v }
        }
        os_unfair_lock_unlock(&scopeLock)
        level = Double(min(1, p * g))
        let digits = Array("0123456789abcdef".utf8)
        func hex(_ a: [Float]) -> String {
            var out = [UInt8](repeating: 0, count: 2048)
            for i in 0..<1024 {
                let b = Int(max(0, min(255, (a[(w + i) & 1023] * g * 128 + 128).rounded())))
                out[i * 2] = digits[b >> 4]; out[i * 2 + 1] = digits[b & 15]
            }
            return String(decoding: out, as: UTF8.self)
        }
        return (hex(l), hex(r))
    }

    // MARK: out
    func setOutput(_ uid: String) {
        output = uid
        UserDefaults.standard.set(uid, forKey: "output")
        audioQ.async { self.restartOut() }
    }
    private func restartOut() {
        outEngine?.stop(); outEngine = nil
        guard !output.isEmpty, let dev = Audio.device(output, input: false) else { return }
        let e = AVAudioEngine()
        guard let au = e.outputNode.audioUnit else { return }
        var id = dev.id
        guard AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr else {
            say("the output would not open"); return
        }
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else { return }
        let ring = self.ring
        let src = AVAudioSourceNode(format: fmt) { _, _, frames, abl in
            let bufs = UnsafeMutableAudioBufferListPointer(abl)
            guard bufs.count >= 2, let a = bufs[0].mData?.assumingMemoryBound(to: Float.self),
                  let b = bufs[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            ring.read(a, b, Int(frames))
            return noErr
        }
        e.attach(src)
        e.connect(src, to: e.mainMixerNode, format: fmt)
        e.mainMixerNode.outputVolume = Float(through)
        do { try e.start(); outEngine = e } catch { say("the output would not start: \(error.localizedDescription)") }
    }

    func stopAll() { audioQ.sync { self.stopIn(); self.outEngine?.stop(); self.outEngine = nil } }
    var json: [String: Any] {
        ["source": source, "source_name": sourceName, "output": output, "output_name": Audio.device(output, input: false)?.name ?? "",
         "gain": gain, "through": through, "level": level, "rate": rate, "problem": problem]
    }
}

/// the running apps (copied from MANTRA_SOUND_RECORDER Audio.swift RunningApps, its devices() made soundApps())
enum RunningApps {
    private typealias Responsible = @convention(c) (pid_t) -> pid_t
    private static let responsibleFn: Responsible? = {
        guard let s = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(s, to: Responsible.self)
    }()
    static func responsible(_ pid: pid_t) -> pid_t { responsibleFn?(pid) ?? pid }
    static func running(_ bundle: String) -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundle).filter { !$0.isTerminated }
    }
    /// the Dock and menu-bar apps CoreAudio sees a sound process of (bundle, name), helpers folded into their app
    static func soundApps() -> [(String, String)] {
        let procs = ProcTap.all()
        var seen: Set<String> = []
        if let me = Bundle.main.bundleIdentifier { seen.insert(me) }
        var out: [(String, String)] = []
        for a in NSWorkspace.shared.runningApplications where !a.isTerminated && a.activationPolicy != .prohibited {
            guard let b = a.bundleIdentifier, !seen.contains(b) else { continue }
            if a.activationPolicy == .accessory && (a.bundleURL?.path ?? "/System/").hasPrefix("/System/") { continue }
            guard procs.contains(where: { ProcTap.belongs($0, to: b, pids: [a.processIdentifier]) }) else { continue }
            seen.insert(b)
            out.append((b, a.localizedName ?? b))
        }
        let own = out.filter { d in !out.contains { d.0 != $0.0 && d.0.hasPrefix($0.0 + ".") } }
        return own.sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
    }
}
