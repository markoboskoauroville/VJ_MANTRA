// E16Remote.swift: the OXI E16's Remote Mode over USB MIDI, ONE file for every Mac app that drives the E16 (canonical copy:
// MANTRA_MANIFEST kits/e16-badge/E16Remote.swift; copy it UNCHANGED into each app, check with cmp; the app defines APP_NAME).
// The Mac takes over the rings and the screen (OXI_CONTROLLER RESEARCH.md §5).
// Sources: OXI's Remote Mode sheet (docs.google.com/spreadsheets/d/1Yccnrluv10QL_PauMmtCt64EtYjfSeZEXKrlrw8P24w,
// gid 1057524829) and charlesvestal/schwung docs/E16_REMOTE.md (the 8-to-7 packing, the ACK, "send EXIT or it stays
// blank"). SysEx goes to USB1 (CoreMIDI "OXI E16 Port 1"), where the OXI App talks too.
// 15.12.2026 (kit v2, Marko: "connect my E16 directly to any application using E16 so it works smooth and fast and reliable"):
// E16RingSender (rings out at once, only the rings that changed, at most 50 a second), E16Port stamps every message with its
// arrival time (onTimed) and gives its CoreMIDI ports back when it goes (replug, handover), `paused` (from OXI_CONTROLLER v40).
import CoreMIDI
import Foundation
import QuartzCore

/// One ring: its colour (0-127 per channel) and how much of it is lit (0...1).
struct Ring: Codable, Equatable {
    var r: Int, g: Int, b: Int
    var amount: Double
    var bipolar = false
}

/// A visible configuration of the device: the screen's title, the sixteen knob labels, the sixteen rings.
struct Look: Codable, Equatable {
    var name: String
    var title: String              // 16 characters on the screen
    var labels: [String]           // 16 × 4 characters
    var rings: [Ring]              // 16
}

enum E16Message {
    static let header: [UInt8] = [0xF0, 0x00, 0x21, 0x5B, 0x02, 0x01]

    /// 8-to-7 packing: per group of up to 7 raw bytes, one byte holding their bit 7 (bit k = byte k), then the bytes
    /// with bit 7 cleared (schwung E16_REMOTE.md: FF 00 80 7F 01 FE 55 AA → 25 7F 00 00 7F 01 7E 55 01 2A).
    static func pack(_ raw: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        var i = 0
        while i < raw.count {
            let group = raw[i..<min(i + 7, raw.count)]
            var msb: UInt8 = 0
            for (k, b) in group.enumerated() where b & 0x80 != 0 { msb |= 1 << UInt8(k) }
            out.append(msb)
            out.append(contentsOf: group.map { $0 & 0x7F })
            i += 7
        }
        return out
    }

    static func sysex(_ id: [UInt8], _ payload: [UInt8] = []) -> [UInt8] {
        header + id + (payload.isEmpty ? [] : pack(payload)) + [0xF7]
    }

    static let enter = sysex([0x06, 0x55])
    static let exit = sysex([0x06, 0x00])
    /// OLED CLEAR (OXI's sheet: "(0x06 optional) 0x07, no payload, clears all display pixels"). v25: the screen at 0.
    static let clear = sysex([0x06, 0x07])

    /// LED RING (06 04): 7-byte chunks, any number of them. `only`: the knobs to send (nil = all sixteen).
    static func rings(_ rings: [Ring], only: [Int]? = nil) -> [UInt8] {
        var raw: [UInt8] = []
        for (i, r) in rings.prefix(16).enumerated() where only?.contains(i) ?? true {
            let amount = Int((max(0, min(1, r.amount)) * 16383).rounded())
            raw += [UInt8(i), c(r.r), c(r.g), c(r.b), UInt8((amount >> 7) & 0x7F), UInt8(amount & 0x7F), r.bipolar ? 1 : 0]
        }
        return sysex([0x06, 0x04], raw)
    }

    /// LABELS: a 16-character title and sixteen 4-character labels, 80 bytes of plain ASCII, space-padded.
    static func labels(title: String, labels: [String]) -> [UInt8] {
        var raw = ascii(title, 16)
        for i in 0..<16 { raw += ascii(i < labels.count ? labels[i] : "", 4) }
        return sysex([0x06, 0x03], raw)
    }

    static func ascii(_ s: String, _ n: Int) -> [UInt8] {
        let bytes = s.uppercased().unicodeScalars.map { $0.isASCII && $0.value >= 32 && $0.value < 127 ? UInt8($0.value) : 0x3F }
        return Array((bytes + Array(repeating: 0x20, count: n)).prefix(n))
    }

    static func c(_ v: Int) -> UInt8 { UInt8(max(0, min(127, v))) }
    /// a ring as the device gets it (colour and 14-bit amount): two rings that send the same bytes are the same ring
    static func wire(_ r: Ring) -> [Int] {
        [Int(c(r.r)), Int(c(r.g)), Int(c(r.b)), Int((max(0, min(1, r.amount)) * 16383).rounded()), r.bipolar ? 1 : 0]
    }
    /// a relative turn in Remote Mode: clockwise 0x01...0x08, counter-clockwise 0x7F...0x78 (speed = size, the device's
    /// own acceleration; measured 13.12.2026: B0 01 7E every 25-50 ms from Marko's hand)
    static func step(_ v: UInt8) -> Int { Int(v) < 64 ? Int(v) : Int(v) - 128 }
}

/// The rings, out at once and smooth (kit v2, 15.12.2026). Before, apps sent all sixteen rings from a 25 Hz (or slower) timer:
/// a turn waited up to 40 ms for the timer and the E16 got 140 bytes per frame for one moving knob. Now:
/// - leading edge: a change goes out IN THE SAME CALL when the last send is older than `minGap` (1/50 s);
/// - trailing edge: a change inside the gap is sent once at its end, with the newest state (nothing is lost, nothing queues);
/// - only the rings whose bytes changed travel (one turned knob = 7 raw bytes instead of 112); all sixteen at least once a
///   second while things change (a ring the device missed is put right within a second).
/// update() may be called from any thread, as often as wanted. reset() after ENTER (the device shows nothing known).
final class E16RingSender {
    let minGap: Double
    private let q = DispatchQueue(label: "mantra.e16.rings", qos: .userInteractive)
    private var sent: [[Int]?] = Array(repeating: nil, count: 16)
    private var want: [Ring]?
    private var lastSend: Double = 0, lastFull: Double = 0
    private var scheduled = false
    private let out: ([UInt8]) -> Void
    /// after each send (on the sender's queue): its time and the knobs it carried
    var onSent: ((Double, [Int]) -> Void)?
    private(set) var sends = 0, bytes = 0

    init(minGap: Double = 1.0 / 50, send: @escaping ([UInt8]) -> Void) { self.minGap = minGap; out = send }

    func update(_ rings: [Ring]) { q.async { self.want = rings; self.flush() } }
    func reset() { q.async { self.sent = Array(repeating: nil, count: 16); self.lastFull = 0 } }

    private func flush() {
        let now = CACurrentMediaTime()
        let wait = lastSend + minGap - now
        if wait > 0 {
            if !scheduled { scheduled = true; q.asyncAfter(deadline: .now() + wait) { self.scheduled = false; self.flush() } }
            return
        }
        guard let w = want else { return }
        want = nil
        var idx: [Int] = []
        for (i, r) in w.prefix(16).enumerated() { let b = E16Message.wire(r); if sent[i] != b { idx.append(i); sent[i] = b } }
        guard !idx.isEmpty else { return }
        let full = now - lastFull > 1
        if full { lastFull = now; for (i, r) in w.prefix(16).enumerated() { sent[i] = E16Message.wire(r) } }
        let msg = E16Message.rings(w, only: full ? nil : idx)
        out(msg)
        lastSend = now; sends += 1; bytes += msg.count
        onSent?(now, idx)
    }
}

/// The E16 on CoreMIDI: its USB1 destination for SysEx, and USB1's source to hear the ACK.
final class E16Port {
    private var client = MIDIClientRef()
    private var out = MIDIPortRef()
    private var input = MIDIPortRef()
    private(set) var destination: MIDIEndpointRef = 0
    private let ackLock = NSCondition()
    private var acked = false
    /// Every incoming message from the device (turns, buttons), for whoever listens.
    var onMessage: (([UInt8]) -> Void)?
    /// the same, with the time it arrived (CACurrentMediaTime, taken on CoreMIDI's thread before any hop): for latency logs
    var onTimed: (([UInt8], Double) -> Void)?
    /// v40 of OXI_CONTROLLER: while another show plays on the E16 this port stands aside: nothing it sends goes out.
    var paused = false

    init?(port: Int = 1) {
        MIDIClientCreateWithBlock(APP_NAME as CFString, &client, nil)
        MIDIOutputPortCreate(client, "out" as CFString, &out)
        guard let d = E16Port.endpoint(destinations: true, port: port) else { return nil }
        destination = d
        MIDIInputPortCreateWithProtocol(client, "in" as CFString, ._1_0, &input) { [weak self] list, _ in
            self?.receive(list)
        }
        if let s = E16Port.endpoint(destinations: false, port: port) { MIDIPortConnectSource(input, s, nil) }
    }

    /// kit v2: a port that goes (unplugged, given to another app, reconnect) gives its CoreMIDI ports and client back, so the
    /// old input stops hearing the device and a replug starts clean
    deinit {
        MIDIPortDispose(input); MIDIPortDispose(out); MIDIClientDispose(client)
    }

    static func name(_ e: MIDIEndpointRef) -> String {
        var s: Unmanaged<CFString>?
        MIDIObjectGetStringProperty(e, kMIDIPropertyDisplayName, &s)
        return (s?.takeRetainedValue() as String?) ?? ""
    }

    static func endpoint(destinations: Bool, port: Int) -> MIDIEndpointRef? {
        let n = destinations ? MIDIGetNumberOfDestinations() : MIDIGetNumberOfSources()
        for i in 0..<n {
            let e = destinations ? MIDIGetDestination(i) : MIDIGetSource(i)
            let nm = name(e)
            if nm.contains("OXI E16") && nm.contains("Port \(port)") { return e }
        }
        return nil
    }

    func send(_ bytes: [UInt8]) {
        if paused { return }
        // SysEx through MIDISendSysex would be asynchronous; a packet list of up to 64 KB is plenty here
        var buffer = [UInt8](repeating: 0, count: bytes.count + 1024)
        buffer.withUnsafeMutableBytes { raw in
            let list = raw.baseAddress!.assumingMemoryBound(to: MIDIPacketList.self)
            let p = MIDIPacketListInit(list)
            _ = bytes.withUnsafeBufferPointer { MIDIPacketListAdd(list, raw.count, p, 0, bytes.count, $0.baseAddress!) }
            MIDISend(out, destination, list)
        }
    }

    /// ENTER until the device says 06 53 (schwung: "send ENTER repeatedly until the ACK arrives").
    func enterRemote(timeout: TimeInterval = 3) -> Bool {
        ackLock.lock(); acked = false; ackLock.unlock()
        let until = Date().addingTimeInterval(timeout)
        while Date() < until {
            send(E16Message.enter)
            ackLock.lock()
            if !acked { ackLock.wait(until: Date().addingTimeInterval(0.25)) }
            let ok = acked
            ackLock.unlock()
            if ok { return true }
        }
        return false
    }

    func exitRemote() { paused = false; send(E16Message.exit) }

    func show(_ look: Look) {
        send(E16Message.labels(title: look.title, labels: look.labels))
        send(E16Message.rings(look.rings))
    }

    private var sysex: [UInt8] = []

    private func receive(_ list: UnsafePointer<MIDIEventList>) {
        // MIDI 1.0 words: 0x2 = channel voice (3 bytes), 0x3 = SysEx 7 in 6-byte packets
        for packet in list.unsafeSequence() {
            // MEASURED 26.10.2026: a pointer to `words` taken inside withUnsafePointer and used after it pointed at a
            // copy already gone: every word read 0 (no turn, no push, never the ACK). The words copied out inside.
            let count = Int(packet.pointee.wordCount)
            let words: [UInt32] = withUnsafeBytes(of: packet.pointee.words) { Array($0.bindMemory(to: UInt32.self).prefix(count)) }
            let t = CACurrentMediaTime()
            var i = 0
            while i < words.count {
                let w = words[i]
                switch w >> 28 {
                case 0x2:
                    let b = [UInt8((w >> 16) & 0xFF), UInt8((w >> 8) & 0xFF), UInt8(w & 0xFF)]
                    onTimed?(b, t); onMessage?(b)
                    i += 1
                case 0x3:
                    let status = (w >> 20) & 0xF, n = Int((w >> 16) & 0xF)
                    let w2 = i + 1 < words.count ? words[i + 1] : 0
                    let bytes = [UInt8((w >> 8) & 0xFF), UInt8(w & 0xFF), UInt8((w2 >> 24) & 0xFF), UInt8((w2 >> 16) & 0xFF), UInt8((w2 >> 8) & 0xFF), UInt8(w2 & 0xFF)]
                    if status == 0 || status == 1 { sysex = [] }
                    sysex += bytes.prefix(n)
                    if status == 0 || status == 3 { gotSysex(sysex) }
                    i += 2
                default: i += 1
                }
            }
        }
    }

    private func gotSysex(_ body: [UInt8]) {
        // the ACK: header without F0 (CoreMIDI's UMP SysEx carries no F0/F7), then 06 53
        let h = Array(E16Message.header.dropFirst())
        if body.count >= h.count + 2, Array(body.prefix(h.count)) == h, body[h.count] == 0x06, body[h.count + 1] == 0x53 {
            ackLock.lock(); acked = true; ackLock.signal(); ackLock.unlock()
        }
        let m = [0xF0] + body + [0xF7]
        onTimed?(m, CACurrentMediaTime()); onMessage?(m)
    }
}
