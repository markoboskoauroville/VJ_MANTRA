// PitchChord.swift: THE EAR (v17, 20.12.2026). Marko: "My application VJ needs to detect which pitch is playing now or which chord
// is playing now and show it on my UI for my MIDI controller ... so even I can play with it."
// One module, no app types in it (other apps take it whole): feed it mono samples at any rate, ask it what plays.
//   NOTE: McLeod's pitch method (MPM) on 4096 samples, converted from Shruti Box Pitch.kt (itself from sevagh/pitch-detection, MIT,
//         Copyright (c) Sevag Hanssian): name, octave, cents, clarity 0..1.
//   CHORD: Hann window of 8192, FFT, the spectral peaks 80-4000 Hz mapped to 12 pitch classes (tuned to aRef, 440 by default)
//         = the chroma, smoothed (about 0.3 s); matched by cosine against chord templates built from HARMONIC note profiles
//         (each note counts with its 2nd, 3rd, 4th harmonic at 0.6^(h-1): Gomez 2006), so the overtones of one note do not read
//         as a chord. Qualities: major, m, 7, maj7, m7, sus2, sus4, dim, aug, 5, and 'note' (one tone). A new name must win four
//         analyses in a row (hysteresis), so it does not flicker. Bass: the strongest pitch class under 250 Hz, smoothed; when it is not the
//         root and one of the chord's notes the name is C/E. Same notes, two names (Dsus4 = Gsus2): the root that is the bass wins.
//   KEY: the chroma summed over about 25 s, against the Krumhansl-Kessler major and minor profiles.
// Tested by the proof table (VJ_MANTRA_PRIVATE proof/v17): generated tones through POST /pitch/analyze, the same code as live.
import Foundation

struct PitchNow {
    var note = ""            // "A4" when one tone is clear, else ""
    var hz = 0.0
    var cents = 0
    var midi = -1            // the single note's MIDI number, -1 = none
    var confidence = 0.0     // 0..1: the template match (chord) or the clarity (note)
    var chord = ""           // "C", "Am7", "C/E", "A4" for one note, "" = nothing / no chord
    var root = -1            // pitch class 0..11
    var quality = ""
    var notes: [Int] = []    // the chord's pitch classes (root first)
    var bass = -1
    var key = ""             // "A minor"
    var keyConfidence = 0.0
    var level = 0.0          // RMS of the last window

    static let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
    static func name(_ pc: Int) -> String { names[((pc % 12) + 12) % 12] }
    var json: [String: Any] {
        ["note": note, "hz": (hz * 100).rounded() / 100, "cents": cents, "midi": midi, "confidence": (confidence * 1000).rounded() / 1000,
         "chord": chord, "root": root >= 0 ? PitchNow.name(root) : "", "quality": quality, "notes": notes.map { PitchNow.name($0) },
         "bass": bass >= 0 ? PitchNow.name(bass) : "", "key": key, "key_confidence": (keyConfidence * 1000).rounded() / 1000,
         "level": (level * 10000).rounded() / 10000]
    }
}

final class PitchChord {
    let rate: Double
    var aRef: Double = 440
    /// quieter than this RMS = nothing plays
    var silence: Float = 0.005
    static let qualities: [(String, [Int])] = [("", [0, 4, 7]), ("m", [0, 3, 7]), ("7", [0, 4, 7, 10]), ("maj7", [0, 4, 7, 11]),
        ("m7", [0, 3, 7, 10]), ("sus2", [0, 2, 7]), ("sus4", [0, 5, 7]), ("dim", [0, 3, 6]), ("aug", [0, 4, 8]), ("5", [0, 7]), ("note", [0])]
    private struct Tpl { let root: Int; let q: Int; let v: [Double] }
    private static let templates: [Tpl] = {
        var out: [Tpl] = []
        for r in 0..<12 {
            for (qi, q) in qualities.enumerated() {
                var v = [Double](repeating: 0, count: 12)
                for i in q.1 { for (h, off) in [(1, 0), (2, 0), (3, 7), (4, 0)] { v[(r + i + off) % 12] += pow(0.6, Double(h - 1)) } }
                let n = sqrt(v.reduce(0) { $0 + $1 * $1 })
                out.append(Tpl(root: r, q: qi, v: v.map { $0 / n }))
            }
        }
        return out
    }()
    // Krumhansl-Kessler key profiles
    private static let kMajor = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    private static let kMinor = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]

    private var smooth = [Double](repeating: 0, count: 12)
    private var bassSmooth = [Double](repeating: 0, count: 12)
    private var keySum = [Double](repeating: 0, count: 12)
    private var shown = (root: -1, q: -1, bass: -1)
    private var cand = (root: -1, q: -1, bass: -1)
    private var candRuns = 0
    private var sinceChange = 0
    private var lowRuns = 0
    private var shownMidi = -1, midiCand = -1, midiRuns = 0
    /// STEADY (default): hold a name 0.6 s, change only when the new one wins clearly; false = FAST
    var steady = true
    private var silentRuns = 0
    /// analyses a second (to turn seconds into smoothing factors)
    var perSecond: Double = 20

    init(rate: Double) { self.rate = rate }
    func reset() {
        smooth = Array(repeating: 0, count: 12); keySum = smooth; bassSmooth = smooth; shown = (-1, -1, -1); cand = shown; candRuns = 0; silentRuns = 0
    }

    /// one analysis of the newest samples (at least 8192 wanted, oldest first). live = smoothing and hysteresis on; off = this window alone.
    func analyse(_ x: [Float], live: Bool = true) -> PitchNow {
        var now = PitchNow()
        let tail = Array(x.suffix(4096))
        var e: Float = 0
        for v in tail { e += v * v }
        let rms = tail.isEmpty ? 0 : sqrt(e / Float(tail.count))
        now.level = Double(rms)
        if rms < silence {
            silentRuns += 1
            if !live || silentRuns > Int(perSecond * 0.4) { shown = (-1, -1, -1); cand = shown; candRuns = 0; for i in 0..<12 { smooth[i] *= 0.5 } }
            (now.key, now.keyConfidence) = keyName()
            return now
        }
        silentRuns = 0
        let (c, peaks) = chroma(Array(x.suffix(8192)))
        let a = live ? 1 - exp(-1 / (perSecond * 0.3)) : 1.0                  // about 0.3 s
        for i in 0..<12 { smooth[i] += (c[i] - smooth[i]) * a }
        let decay = exp(-1 / (perSecond * 25))                                 // the key: about 25 s
        let tot = c.reduce(0, +)
        if tot > 0 { for i in 0..<12 { keySum[i] = keySum[i] * (live ? decay : 1) + c[i] * c[i] / tot } }
        // the bass (v17 after the song test: the lowest peak alone read kick drums as F): the pitch classes of the peaks under
        // 250 Hz, smoothed like the chroma; a class holding over 40 % of that low energy is the bass
        var low = [Double](repeating: 0, count: 12)
        for p in peaks where p.hz < 250 { low[(Int(p.midi.rounded()) % 12 + 12) % 12] += p.mag * 250 / p.hz }   // the lower, the more bass
        for i in 0..<12 { bassSmooth[i] += (low[i] - bassSmooth[i]) * a }
        let lowSum = bassSmooth.reduce(0, +)
        let bi = bassSmooth.indices.max { bassSmooth[$0] < bassSmooth[$1] } ?? 0
        let bass = lowSum > 0 && bassSmooth[bi] / lowSum > 0.4 ? bi : -1
        // the best template
        let cn = norm(smooth)
        var scored: [(Double, Tpl)] = PitchChord.templates.map { t in (zip(cn, t.v).reduce(0) { $0 + $1.0 * $1.1 }, t) }
        scored.sort { $0.0 > $1.0 }
        var best = scored[0]
        // same notes, two names: the one whose root is the bass
        if bass >= 0, best.1.root != bass, let alt = scored.prefix(6).first(where: { $0.1.root == bass && best.0 - $0.0 < 0.01 }) { best = alt }
        let pick = (root: best.1.root, q: best.1.q, bass: -1)
        // v19 STEADY (strategy, after the song strip): a name stays at least 0.6 s, and a new one must win CLEARLY (its score over the
        // shown one's by `margin`) for 0.6 s in a row. FAST = the v17 way: four analyses (0.2 s), no margin.
        sinceChange += 1
        let need = steady ? Int((perSecond * 0.6).rounded()) : 4
        let oldScore = scored.first { $0.1.root == shown.root && $0.1.q == shown.q }?.0 ?? 0
        let clear = !steady || best.0 - oldScore >= 0.03
        if !live || shown.root < 0 { shown = pick; candRuns = 0; sinceChange = 0 }
        else if pick != shown && clear {
            if pick == cand { candRuns += 1 } else { cand = pick; candRuns = 1 }
            if candRuns >= need && sinceChange >= need { shown = pick; candRuns = 0; sinceChange = 0 }
        } else { candRuns = 0 }
        let shownScore = scored.first { $0.1.root == shown.root && $0.1.q == shown.q }?.0 ?? best.0
        now.confidence = max(0, min(1, (shownScore - 0.6) / 0.4))
        // nothing that fits: no chord. STEADY: only after 0.6 s of not fitting (a dip must not blank the name: song 2 of the v19 test
        // flipped C#m7 / nothing 140 times in 30 s)
        lowRuns = shownScore < 0.6 ? lowRuns + 1 : 0
        if shownScore < 0.6 && (!steady || !live || lowRuns >= need) { (now.key, now.keyConfidence) = keyName(); return now }
        let q = PitchChord.qualities[shown.q]
        now.root = shown.root; now.quality = q.0
        now.notes = q.1.map { (shown.root + $0) % 12 }
        now.bass = bass
        if q.0 == "note" {
            // one tone: its octave and cents from MPM (only when MPM agrees with the chroma's pitch class)
            let (hz, clarity) = PitchChord.mpm(tail, rate: rate)
            if let hz {
                let m = 69 + 12 * log2(hz / aRef)
                let n = Int(m.rounded())
                if (n % 12 + 12) % 12 == shown.root {
                    now.midi = n; now.hz = hz; now.cents = Int(((m - Double(n)) * 100).rounded())
                    now.note = PitchNow.name(n) + String(n / 12 - 1)
                    now.confidence = clarity
                }
            }
            if now.midi < 0, let p = peaks.filter({ (Int($0.midi.rounded()) % 12 + 12) % 12 == shown.root }).max(by: { $0.mag < $1.mag }) {
                let n = Int(p.midi.rounded())
                now.midi = n; now.hz = p.hz; now.cents = Int(((p.midi - Double(n)) * 100).rounded())
                now.note = PitchNow.name(n) + String(n / 12 - 1)
            }
            // STEADY: the octave held too (v19 test: on a full mix one B jumped B3 / B4 / B2 80 times in 30 s): a new octave of the
            // same note shows only after 0.6 s; the cents stay live
            if steady && live && now.midi >= 0 {
                if shownMidi >= 0 && (shownMidi % 12) == (now.midi % 12) && shownMidi != now.midi {
                    if now.midi == midiCand { midiRuns += 1 } else { midiCand = now.midi; midiRuns = 1 }
                    if midiRuns >= need { shownMidi = now.midi; midiRuns = 0 }
                } else { shownMidi = now.midi; midiRuns = 0 }
                if shownMidi != now.midi {
                    now.hz *= pow(2, Double(shownMidi - now.midi) / 12); now.midi = shownMidi
                    now.note = PitchNow.name(shownMidi) + String(shownMidi / 12 - 1)
                }
            }
            now.chord = now.note.isEmpty ? PitchNow.name(shown.root) : now.note
        } else {
            // C/E: only when the bass is one of the chord's own notes (an inversion); another bass is shown as BASS, not in the name
            now.chord = PitchNow.name(shown.root) + q.0 + (bass >= 0 && bass != shown.root && now.notes.contains(bass) ? "/" + PitchNow.name(bass) : "")
        }
        (now.key, now.keyConfidence) = keyName()
        return now
    }

    private func keyName() -> (String, Double) {
        let s = keySum.reduce(0, +)
        guard s > 0.5 else { return ("", 0) }
        var best = (-2.0, 0, true)
        for r in 0..<12 {
            for major in [true, false] {
                let p = major ? PitchChord.kMajor : PitchChord.kMinor
                let rot = (0..<12).map { p[(($0 - r) % 12 + 12) % 12] }
                let c = PitchChord.corr(keySum, rot)
                if c > best.0 { best = (c, r, major) }
            }
        }
        return (PitchNow.name(best.1) + (best.2 ? " major" : " minor"), max(0, best.0))
    }
    private static func corr(_ a: [Double], _ b: [Double]) -> Double {
        let ma = a.reduce(0, +) / 12, mb = b.reduce(0, +) / 12
        var n = 0.0, da = 0.0, db = 0.0
        for i in 0..<12 { n += (a[i] - ma) * (b[i] - mb); da += (a[i] - ma) * (a[i] - ma); db += (b[i] - mb) * (b[i] - mb) }
        return da > 0 && db > 0 ? n / sqrt(da * db) : 0
    }
    private func norm(_ v: [Double]) -> [Double] { let n = sqrt(v.reduce(0) { $0 + $1 * $1 }); return n > 0 ? v.map { $0 / n } : v }

    struct Peak { let hz: Double; let mag: Double; let midi: Double }
    /// the 12-class chroma of the window from its spectral peaks (80-4000 Hz), and the peaks themselves, lowest first
    func chroma(_ x: [Float]) -> ([Double], [Peak]) {
        var n = 1
        while n < x.count { n <<= 1 }
        n = max(n, 1024)
        var re = [Double](repeating: 0, count: n), im = re
        let len = x.count
        for i in 0..<len { re[i] = Double(x[i]) * (0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(max(1, len - 1)))) }
        PitchChord.fft(&re, &im, inverse: false)
        let half = n / 2
        var m = [Double](repeating: 0, count: half + 1)
        for k in 0...half { m[k] = sqrt(re[k] * re[k] + im[k] * im[k]) }
        let mx = m.max() ?? 0
        var c = [Double](repeating: 0, count: 12)
        var peaks: [Peak] = []
        guard mx > 0 else { return (c, peaks) }
        let binHz = rate / Double(n)
        for k in 2..<half {
            let f = Double(k) * binHz
            if f < 80 { continue }
            if f > 4000 { break }
            guard m[k] > m[k - 1], m[k] >= m[k + 1], m[k] > mx * 0.02 else { continue }
            let a = log(m[k - 1] + 1e-12), b = log(m[k]), cc = log(m[k + 1] + 1e-12)
            let den = a - 2 * b + cc
            let d = den != 0 ? 0.5 * (a - cc) / den : 0
            let fr = (Double(k) + d) * binHz
            let midi = 69 + 12 * log2(fr / aRef)
            c[(Int(midi.rounded()) % 12 + 12) % 12] += m[k]
            peaks.append(Peak(hz: fr, mag: m[k], midi: midi))
        }
        return (c, peaks)
    }

    // MARK: MPM (Shruti Box Pitch.kt, converted)
    static let lowHz = 60.0, highHz = 1500.0, clarityMin = 0.6
    static func mpm(_ x: [Float], rate: Double) -> (Double?, Double) {
        let len = x.count
        guard len >= 64 else { return (nil, 0) }
        var energy = 0.0
        for v in x { energy += Double(v) * Double(v) }
        if sqrt(energy / Double(len)) < 0.005 { return (nil, 0) }
        var size = 1
        while size < 2 * len { size <<= 1 }
        var re = [Double](repeating: 0, count: size), im = re
        for i in 0..<len { re[i] = Double(x[i]) }
        fft(&re, &im, inverse: false)
        for i in 0..<size { re[i] = re[i] * re[i] + im[i] * im[i]; im[i] = 0 }
        fft(&re, &im, inverse: true)
        let maxTau = min(len - 2, Int(rate / lowHz))
        var nsdf = [Double](repeating: 0, count: maxTau + 1)
        var m = 2 * re[0]
        for tau in 0...maxTau {
            if tau > 0 { let a = Double(x[tau - 1]), b = Double(x[len - tau]); m -= a * a + b * b }
            nsdf[tau] = m > 1e-12 ? 2 * re[tau] / m : 0
        }
        var highest = 0.0
        var est: [(Double, Double)] = []
        for i in peaks(nsdf) where nsdf[i] > 0.5 {
            let e = parabola(nsdf, i); est.append(e); highest = max(highest, e.1)
        }
        guard !est.isEmpty, highest >= clarityMin, let p = est.first(where: { $0.1 >= 0.93 * highest }) else { return (nil, highest) }
        let hz = rate / p.0
        return ((lowHz...highHz).contains(hz) ? hz : nil, min(1, highest))
    }
    private static func peaks(_ a: [Double]) -> [Int] {
        var out: [Int] = []
        let size = a.count
        var pos = 0, cur = 0
        while pos < (size - 1) / 3 && a[pos] > 0 { pos += 1 }
        while pos < size - 1 && a[pos] <= 0 { pos += 1 }
        if pos == 0 { pos = 1 }
        while pos < size - 1 {
            if a[pos] > a[pos - 1] && a[pos] >= a[pos + 1] && (cur == 0 || a[pos] > a[cur]) { cur = pos }
            pos += 1
            if pos < size - 1 && a[pos] <= 0 {
                if cur > 0 { out.append(cur); cur = 0 }
                while pos < size - 1 && a[pos] <= 0 { pos += 1 }
            }
        }
        if cur > 0 { out.append(cur) }
        return out
    }
    private static func parabola(_ a: [Double], _ x: Int) -> (Double, Double) {
        if x < 1 || x >= a.count - 1 { return (Double(x), a[x]) }
        let den = a[x + 1] + a[x - 1] - 2 * a[x], d = a[x - 1] - a[x + 1]
        return den == 0 ? (Double(x), a[x]) : (Double(x) + d / (2 * den), a[x] - d * d / (8 * den))
    }
    /// in-place radix-2 FFT; the inverse is scaled by 1/n (Pitch.kt fft)
    static func fft(_ re: inout [Double], _ im: inout [Double], inverse: Bool) {
        let n = re.count
        var j = 0
        for i in 1..<n {
            var bit = n >> 1
            while j & bit != 0 { j ^= bit; bit >>= 1 }
            j ^= bit
            if i < j { re.swapAt(i, j); im.swapAt(i, j) }
        }
        var len = 2
        while len <= n {
            let ang = 2 * Double.pi / Double(len) * (inverse ? 1 : -1)
            let wr = cos(ang), wi = sin(ang)
            var i = 0
            while i < n {
                var cr = 1.0, ci = 0.0
                for k in 0..<(len / 2) {
                    let ur = re[i + k], ui = im[i + k]
                    let vr = re[i + k + len / 2] * cr - im[i + k + len / 2] * ci
                    let vi = re[i + k + len / 2] * ci + im[i + k + len / 2] * cr
                    re[i + k] = ur + vr; im[i + k] = ui + vi
                    re[i + k + len / 2] = ur - vr; im[i + k + len / 2] = ui - vi
                    let t = cr * wr - ci * wi; ci = cr * wi + ci * wr; cr = t
                }
                i += len
            }
            len <<= 1
        }
        if inverse { for i in 0..<n { re[i] /= Double(n); im[i] /= Double(n) } }
    }
}
