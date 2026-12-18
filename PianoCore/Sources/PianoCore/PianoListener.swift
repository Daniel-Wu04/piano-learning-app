// PianoListener: hears which piano keys were struck, from microphone samples.
//
// Plain DSP, Foundation + Accelerate only (no AVFoundation, no model). Causal: a decision at time t
// uses only samples up to t. The output does not depend on how the samples are cut into blocks.
// Moved in from the listener study of 2026-12-17 (FINDINGS.md), where every parameter was tuned on
// one song (Daylight) and checked on two held-out songs; retune only with the study's harness.
//
// Method, every hop (512 samples):
//  1. Spectrum: FFT of the last 4096 samples (Hann window), magnitudes compressed by a power
//     (square root), so a loud partial does not drown a quiet one.
//  2. Rise: how much each frequency bin grew compared with its lowest value over the previous
//     `riseSpan` hops. A newly struck note shows up as a rise at its partials; notes that are
//     already ringing only fade and show no rise. Half the local mean rise is subtracted
//     (whitening), so a broadband thump (the hammer, a knock) does not count.
//  3. Explain the rise with keys, strongest first: each key's salience is a weighted sum of the
//     rise at its partials (its fundamental frequency and whole-number multiples, stretched a
//     little as real strings are). The strongest key is taken, its share of each partial is removed
//     from the rise, and the search repeats. Removing a key's partials stops its octave-above and
//     fifth-above "shadows" from being heard as keys of their own.
//  4. A key fires (one key-down event) when it has been taken above its bar in `confirmHops` hops
//     in a row; it re-arms once its own rise has died down.
//  When told which keys the song expects next, all keys still compete on salience in step 3; only
//  the bar to fire changes: expected keys need less, other keys more.
//  With `autoLevel` on, every bar also follows how loud the piano arrives (see
//  `ListenerSettings.autoLevel`).

import Accelerate
import Foundation

/// One key the listener heard struck.
public struct HeardKey: Sendable, Equatable {
    public var midi: Int
    /// Seconds of audio the listener had consumed when it decided (the end of the 512-sample hop
    /// that made the decision), counted from the first sample it was given. It is the listener's own
    /// sample clock, not song time: the note started about 35 ms (expected key) to 60 ms (blind)
    /// before it (the study's median delays), plus whatever latency the audio input adds before
    /// the samples arrive.
    public var time: Double
    /// Salience divided by the bar it had to clear (1 = just cleared).
    public var strength: Float
    /// The key was in the expected set when it was heard.
    public var expected: Bool
}

public struct ListenerSettings: Sendable {
    public var sampleRate: Double
    public var fftSize = 4096
    public var hop = 512
    public var lowestMidi = 33          // A1
    public var highestMidi = 100        // E7
    public var maxFrequency = 7000.0
    public var compression: Float = 0.5
    public var riseSpan = 8
    /// Weight of partial h of a key with fundamental f: (f + alpha) / (h f + beta) (Klapuri 2006).
    public var alpha = 110.0
    public var beta = 320.0
    public var maxPartials = 16
    public var toleranceCents = 40.0
    /// String stiffness: partial h sits at h f sqrt(1 + B h^2).
    public var inharmonicity = 0.0002
    /// Salience a key must reach to be accepted (compressed units, full-scale sine = 1), at the
    /// reference level. With `autoLevel` on it is scaled by the measured level.
    public var threshold: Float = 0.08
    /// A further key in the same hop needs at least this fraction of the strongest key's salience.
    public var relativeFloor: Float = 0.15
    public var maxNewKeys = 6
    /// Partial removal: amount = min(observed, smoothFactor * mean of neighbouring partials).
    public var smoothFactor: Float = 1.5
    /// A fired key re-arms when its salience falls below this fraction of its peak since firing.
    public var rearmFraction: Float = 0.3
    /// ... and never sooner than this after firing (the tail of a key's own rise lasts about
    /// 0.15 s; the songs strike a key again 0.2 s apart at the closest).
    public var minRearmSeconds = 0.12
    /// Hops a key must be accepted in a row before it fires (blind, and unexpected keys).
    public var confirmHops = 2
    /// Hops an expected key must be accepted in a row before it fires.
    public var expectedConfirmHops = 1
    /// Noise floor: rise is reduced by noiseFactor x (slow per-bin minimum).
    public var noiseFactor: Float = 0   // off: it cost right notes and did not cut false keys
    /// Seconds over which the per-bin noise floor rises (it falls at once).
    public var noiseRiseSeconds = 2.0
    /// Sub-octave check: before accepting key c, if the odd partials (1, 3, 5, 7) of c - 12 carry at
    /// least this fraction of c's salience, c - 12 is taken instead (its even partials are c's).
    public var octaveOdd: Float = 0.2
    /// The sub-octave check applies only when c - 12 itself fired within this many seconds (it is
    /// still ringing, and a re-strike of a ringing key shows little rise at its fundamental).
    public var octaveRingSeconds = 2.0
    /// Whitening: rise is reduced by whiten x (mean rise over +-whitenBins bins), so a broadband
    /// thump (the hammer, a knock, noise) that lifts every bin a little does not count.
    public var whiten: Float = 0.5
    public var whitenBins = 6
    /// Once one key in a hop has cleared its bar, further keys of that hop need only this
    /// fraction of their bar (a chord: the onset is certain, only its keys are in question).
    public var chordScale: Float = 1.0
    /// Expected keys need threshold x expectedScale; other keys need threshold x unexpectedScale.
    public var expectedScale: Float = 0.6
    public var unexpectedScale: Float = 1.6
    /// When expecting, also report keys that were not expected.
    public var reportUnexpected = true
    /// Follow how loud the piano arrives, so a quiet or a loud piano is heard as at the reference
    /// level the listener was tuned at (the study's clean renders, mean RMS 0.0211 of full scale).
    ///
    /// Every salience grows with the input level and nothing else in the decisions does except the
    /// bar (`threshold` and the bars made from it), so the listener moves the bar, not the sound.
    /// It measures the level on the keys it fires: a fired key's highest salience over the next
    /// `levelPeakHops` hops (93 ms) is one sample of how loud a note arrived. While an expected set
    /// is given (`setExpected` with a set, even an empty one), only keys that were expected when
    /// they fired give samples, so sound that is not the song (talking, another instrument) does
    /// not move the level, and an empty set holds it where it is. Blind, every fired key gives
    /// one. The level is the 90th percentile of the last 32 samples: the loudest notes are heard
    /// at any level, so it is not fooled by the soft notes a too-high bar misses, and false keys,
    /// which peak low, do not pull it down. Before the third sample the reference level is
    /// assumed. An error under 4 dB is left alone (the song, the hands and the room move the
    /// measure that much at the same input level, and correcting that would change what the study
    /// tuned); from 8 dB on it is corrected in full, and in between the correction ramps up. It
    /// never turns the level up or down by more than 20 dB. Silence, steady noise and knocks fire
    /// no keys, so they never move the level.
    ///
    /// Turning the level down (raising the bar for a loud piano) can only remove keys, so it is
    /// always allowed. Turning it up (lowering the bar) needs evidence that someone is playing: at
    /// least 8 level samples in the last 10 s of audio. A few weak fires a minute (talking that
    /// happens to fire an expected key) never turn it up. 12 dB below the reference, the study's
    /// songs were turned up after their first 8 to 12 notes while expecting (9 to 26 blind); the
    /// turn-up lets go again whenever the last 10 s hold fewer than 8 samples.
    ///
    /// Off: exactly the study's listener, with its fixed bar.
    public var autoLevel = true

    // autoLevel's own settings. Internal: tuned with the study's harness on Daylight, not for apps.
    /// The `levelQuantile` of the level samples at the reference level (Daylight, clean, blind).
    var levelReference: Float = 0.243
    /// Which quantile of the recent samples is the level: the loudest notes are heard at any
    /// level, and false keys (which peak low) do not move it.
    var levelQuantile: Float = 0.9
    /// The level is taken over this many most recent samples.
    var levelWindowNotes = 32
    /// Before this many samples the reference level is assumed.
    var levelMinNotes = 3
    /// Hops after a key fires over which its highest salience is taken as its level sample.
    var levelPeakHops = 8
    /// Level errors up to this many dB (input amplitude) are not corrected.
    var levelDeadbandDb = 4.0
    /// From this many dB on the error is corrected in full; in between the correction ramps up.
    var levelFullDb = 8.0
    /// The most the listener turns the level up (lowers the bar), in dB of input amplitude.
    var maxLevelBoostDb = 20.0
    /// The most the listener turns the level down (raises the bar), in dB of input amplitude.
    var maxLevelCutDb = 20.0
    /// The level is turned up (the bar lowered) only while at least this many level samples
    /// arrived in the last `levelBoostSeconds` of audio: someone is evidently playing. 0 lets it
    /// turn up at any time. Turning down (raising the bar) is never held back.
    var levelBoostNotes = 8
    /// See `levelBoostNotes`.
    var levelBoostSeconds = 10.0

    public init(sampleRate: Double) { self.sampleRate = sampleRate }
}

/// Hears piano keys in microphone samples: feed it samples with `process`, get back the keys it
/// heard struck.
///
/// Not `Sendable`: one owner calls it, from one queue or thread at a time (never from two at
/// once). Each hop allocates a few small arrays, so do not call it on the real-time audio render
/// thread; a serial queue fed from the input tap is the intended use. The level `autoLevel`
/// measured stays for the listener's lifetime; make a new listener to start from the reference.
public final class PianoListener {
    public let settings: ListenerSettings
    private let keyCount: Int
    private let binCount: Int
    private let log2n: vDSP_Length
    private let fftSetup: FFTSetup
    private var window: [Float]
    private var ring: [Float]
    private var ringPos = 0
    private var samplesSeen = 0
    private var samplesSinceHop = 0
    private var frame: [Float]
    private var real: [Float]
    private var imag: [Float]
    private var spectrum: [Float]
    private var history: [[Float]]
    private var historyPos = 0
    private var historyFilled = 0
    private var floor: [Float]
    private var floorRise: Float
    private var minPrev: [Float]
    private var rise: [Float]
    private var residual: [Float]
    private var magScale: Float

    private struct Partial { var lo: Int; var hi: Int; var weight: Float }
    private var partials: [[Partial]]
    private var armed: [Bool]
    private var peakSinceFire: [Float]
    private var streak: [Int]
    private var expected = Set<Int>()
    private var expecting = false
    private var salience: [Float]
    private var amps: [Float]

    // autoLevel state. Internal (not public) so the study's harness can read it.
    /// Every bar is multiplied by this: 1 at the reference level, below 1 for a quieter piano.
    private(set) var levelScale: Float = 1
    /// ln(level / levelReference): 0 at the reference level.
    private(set) var levelEstimate: Float = 0
    /// Level samples taken so far.
    private(set) var levelNotes = 0
    /// The most recent level samples, ln(peak / levelReference), oldest overwritten first.
    private var levelWindow: [Float] = []
    /// Per key: highest salience since it fired, while its level sample is being taken.
    private var levelPeak: [Float]
    /// Per key: hop at which its level sample is taken, or -1 when none is being taken.
    private var levelDue: [Int]
    /// Hops at which the last `levelBoostNotes` level samples arrived, oldest overwritten first.
    private var levelArrivals: [Int]
    /// `levelBoostSeconds` in hops.
    private let levelBoostHops: Int

    public init(settings: ListenerSettings) {
        self.settings = settings
        let n = settings.fftSize
        log2n = vDSP_Length(log2(Double(n)).rounded())
        fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        window = [Float](repeating: 0, count: n)
        vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        var windowSum: Float = 0
        vDSP_sve(window, 1, &windowSum, vDSP_Length(n))
        magScale = 1 / windowSum   // zrip output is 2x the DFT; a sine of amplitude A -> A
        ring = [Float](repeating: 0, count: n)
        frame = [Float](repeating: 0, count: n)
        real = [Float](repeating: 0, count: n / 2)
        imag = [Float](repeating: 0, count: n / 2)
        let binWidth = settings.sampleRate / Double(n)
        binCount = min(n / 2, Int((settings.maxFrequency * 1.05) / binWidth) + 3)
        spectrum = [Float](repeating: 0, count: binCount)
        history = Array(repeating: [Float](repeating: 0, count: binCount), count: settings.riseSpan)
        floor = [Float](repeating: 0, count: binCount)
        let hopsPerSecond = Float(settings.sampleRate / Double(settings.hop))
        floorRise = powf(10, 1 / (Float(settings.noiseRiseSeconds) * hopsPerSecond)) // x10 per noiseRiseSeconds
        minPrev = [Float](repeating: 0, count: binCount)
        rise = [Float](repeating: 0, count: binCount)
        residual = [Float](repeating: 0, count: binCount)
        keyCount = settings.highestMidi - settings.lowestMidi + 1
        var table: [[Partial]] = []
        for k in 0..<keyCount {
            let midi = settings.lowestMidi + k
            let f0 = 440 * pow(2, Double(midi - 69) / 12)
            var list: [Partial] = []
            for h in 1...settings.maxPartials {
                let hd = Double(h)
                let f = hd * f0 * sqrt(1 + settings.inharmonicity * hd * hd)
                if f > settings.maxFrequency { break }
                let tol = f * (pow(2, settings.toleranceCents / 1200) - 1)
                var lo = Int(((f - tol) / binWidth).rounded())
                var hi = Int(((f + tol) / binWidth).rounded())
                lo = max(1, lo); hi = min(binCount - 1, max(hi, lo))
                let w = Float((f0 + settings.alpha) / (hd * f0 + settings.beta))
                list.append(Partial(lo: lo, hi: hi, weight: w))
            }
            table.append(list)
        }
        partials = table
        armed = [Bool](repeating: true, count: keyCount)
        peakSinceFire = [Float](repeating: 0, count: keyCount)
        streak = [Int](repeating: 0, count: keyCount)
        salience = [Float](repeating: 0, count: keyCount)
        amps = [Float](repeating: 0, count: settings.maxPartials)
        levelPeak = [Float](repeating: 0, count: keyCount)
        levelDue = [Int](repeating: -1, count: keyCount)
        levelArrivals = [Int](repeating: Int.min / 2, count: max(settings.levelBoostNotes, 0))
        levelBoostHops = Int((settings.levelBoostSeconds * settings.sampleRate / Double(settings.hop)).rounded())
    }

    deinit { vDSP_destroy_fftsetup(fftSetup) }

    /// The keys the song wants next (MIDI numbers), or nil to listen blind. May be called between
    /// any two `process` calls; it applies to every hop completed from the next call on, until it
    /// is called again. A key leaves the set only when the caller sends a new set. With a set,
    /// only expected keys adjust `autoLevel`'s level; pass an empty set while nothing is judged
    /// (paused, before the start) to hold the level.
    public func setExpected(_ keys: Set<Int>?) {
        if let keys {
            expected = keys
            expecting = true
        } else {
            expected = []
            expecting = false
        }
    }

    /// Feeds samples (mono, `settings.sampleRate`, full scale = 1) and returns the keys decided on
    /// in the hops these samples completed, oldest first. Any number of samples per call works and
    /// gives the same decisions; a decision is returned at the end of the call that completed its
    /// hop, so a long call delays it by up to the call's length.
    public func process(_ samples: [Float]) -> [HeardKey] {
        samples.withUnsafeBufferPointer { process($0) }
    }

    /// As `process(_: [Float])`, without copying the samples.
    public func process(_ samples: UnsafeBufferPointer<Float>) -> [HeardKey] {
        var out: [HeardKey] = []
        let n = settings.fftSize
        for s in samples {
            ring[ringPos] = s
            ringPos = (ringPos + 1) % n
            samplesSeen += 1
            samplesSinceHop += 1
            if samplesSinceHop == settings.hop {
                samplesSinceHop = 0
                if samplesSeen >= settings.hop { analyseHop(into: &out) }
            }
        }
        return out
    }

    // MARK: - One hop

    private func analyseHop(into out: inout [HeardKey]) {
        let n = settings.fftSize
        // Oldest sample first.
        let tailCount = n - ringPos
        ring.withUnsafeBufferPointer { r in
            frame.withUnsafeMutableBufferPointer { f in
                f.baseAddress!.update(from: r.baseAddress! + ringPos, count: tailCount)
                (f.baseAddress! + tailCount).update(from: r.baseAddress!, count: ringPos)
            }
        }
        vDSP_vmul(frame, 1, window, 1, &frame, 1, vDSP_Length(n))
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                frame.withUnsafeBufferPointer { fp in
                    fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                ip[0] = 0 // packed Nyquist; bin 0 is DC and is not used
                var count = Int32(binCount)
                spectrum.withUnsafeMutableBufferPointer { sp in
                    vDSP_zvabs(&split, 1, sp.baseAddress!, 1, vDSP_Length(binCount))
                    var scale = magScale
                    vDSP_vsmul(sp.baseAddress!, 1, &scale, sp.baseAddress!, 1, vDSP_Length(binCount))
                    if settings.compression == 0.5 {
                        vvsqrtf(sp.baseAddress!, sp.baseAddress!, &count)
                    } else {
                        var ps = [Float](repeating: settings.compression, count: binCount)
                        vvpowf(sp.baseAddress!, &ps, sp.baseAddress!, &count)
                    }
                }
            }
        }

        // Rise against the minimum of the previous riseSpan spectra.
        let bins = vDSP_Length(binCount)
        if historyFilled == 0 {
            minPrev = spectrum
        } else {
            minPrev = history[(historyPos + settings.riseSpan - 1) % settings.riseSpan]
            for i in 0..<min(historyFilled, settings.riseSpan) {
                vDSP_vmin(minPrev, 1, history[i], 1, &minPrev, 1, bins)
            }
        }
        vDSP_vsub(minPrev, 1, spectrum, 1, &rise, 1, bins)   // spectrum - minPrev
        // Noise floor: follows a bin down at once, up slowly.
        for b in 0..<binCount {
            let up = floor[b] == 0 ? spectrum[b] : floor[b] * floorRise
            floor[b] = min(spectrum[b], up)
        }
        var nf = -settings.noiseFactor
        vDSP_vsma(floor, 1, &nf, rise, 1, &rise, 1, bins)   // rise - noiseFactor * floor
        var zero: Float = 0
        vDSP_vthr(rise, 1, &zero, &rise, 1, bins)
        for b in 0..<binCount where rise[b] < 0 { rise[b] = 0 }
        if settings.whiten > 0 { whitenRise() }
        history[historyPos] = spectrum
        historyPos = (historyPos + 1) % settings.riseSpan
        historyFilled = min(historyFilled + 1, settings.riseSpan)

        hopIndex += 1
        let time = Double(samplesSeen) / settings.sampleRate
        let accepted = explainRise()

        // Fire, re-arm.
        var acceptedSet = [Bool](repeating: false, count: keyCount)
        for a in accepted where a.canFire { acceptedSet[a.key] = true }
        for k in 0..<keyCount {
            if acceptedSet[k] {
                streak[k] += 1
            } else {
                streak[k] = 0
            }
            if !armed[k] {
                peakSinceFire[k] = max(peakSinceFire[k], initialSalience[k])
                let since = Double(hopIndex - lastFireHop[k]) * Double(settings.hop) / settings.sampleRate
                if since >= settings.minRearmSeconds && initialSalience[k] < settings.rearmFraction * peakSinceFire[k] {
                    armed[k] = true
                }
            }
        }
        for a in accepted where a.canFire && armed[a.key]
            && streak[a.key] >= (a.isExpected ? settings.expectedConfirmHops : settings.confirmHops) {
            if a.isExpected || !expecting || settings.reportUnexpected {
                out.append(HeardKey(midi: settings.lowestMidi + a.key, time: time,
                                    strength: a.strength, expected: a.isExpected))
            }
            armed[a.key] = false
            peakSinceFire[a.key] = initialSalience[a.key]
            lastFireHop[a.key] = hopIndex
            // While expecting, only a key the song wanted is taken as the piano: talking or other
            // sound that fires unexpected keys must not move the level (an empty set freezes it).
            if settings.autoLevel && (a.isExpected || !expecting) { startLevelSample(of: a.key) }
        }
        if settings.autoLevel {
            measureLevel()
            updateLevelScale()
        }
    }

    private var initialSalience: [Float] = []
    private var hopIndex = 0
    private lazy var lastFireHop = [Int](repeating: Int.min / 2, count: keyCount)
    private var prefix: [Float] = []

    /// rise[b] -= whiten * mean(rise[b-W...b+W]), floored at zero.
    private func whitenRise() {
        let w = settings.whitenBins
        if prefix.count != binCount + 1 { prefix = [Float](repeating: 0, count: binCount + 1) }
        var acc: Float = 0
        for b in 0..<binCount { acc += rise[b]; prefix[b + 1] = acc }
        var out = rise
        for b in 0..<binCount {
            let lo = max(0, b - w), hi = min(binCount - 1, b + w)
            let mean = (prefix[hi + 1] - prefix[lo]) / Float(hi - lo + 1)
            out[b] = max(0, rise[b] - settings.whiten * mean)
        }
        rise = out
    }

    private struct Accepted { var key: Int; var strength: Float; var isExpected: Bool; var canFire: Bool }

    /// Greedy explanation of the rise by keys. All keys compete on salience; a key that wins is
    /// removed from the rise whether or not it may fire, so a note that is still rising keeps the
    /// credit for its own partials. Only the bar to fire depends on whether the key is expected.
    private func explainRise() -> [Accepted] {
        residual = rise
        for k in 0..<keyCount { salience[k] = keySalience(k) }
        initialSalience = salience
        var accepted: [Accepted] = []
        var taken = [Bool](repeating: false, count: keyCount)
        var strongest: Float = 0
        let base = settings.threshold * levelScale
        let expectedBar = base * settings.expectedScale
        let otherBar = expecting ? base * settings.unexpectedScale : base
        let lowestBar = expecting ? min(expectedBar, otherBar) : base
        var isExpected = [Bool](repeating: false, count: keyCount)
        if expecting {
            for m in expected where m >= settings.lowestMidi && m <= settings.highestMidi {
                isExpected[m - settings.lowestMidi] = true
            }
        }
        while accepted.count < settings.maxNewKeys {
            var best = -1
            var bestSal: Float = 0
            for k in 0..<keyCount where !taken[k] {
                let s = keySalience(k)
                if s > bestSal { bestSal = s; best = k }
            }
            guard best >= 0, bestSal >= lowestBar * settings.chordScale, bestSal >= settings.relativeFloor * strongest else { break }
            if settings.octaveOdd > 0 && !isExpected[best] {
                // At most two octaves down, only onto a key that is still ringing.
                for _ in 0..<2 {
                    let sub = best - 12
                    guard sub >= 0, !taken[sub],
                          Double(hopIndex - lastFireHop[sub]) * Double(settings.hop) / settings.sampleRate <= settings.octaveRingSeconds
                    else { break }
                    let subSal = keySalience(sub)
                    if subSal >= lowestBar && oddSalience(sub) >= settings.octaveOdd * bestSal {
                        best = sub; bestSal = subSal
                    } else { break }
                }
            }
            taken[best] = true
            strongest = max(strongest, bestSal)
            var bar = isExpected[best] ? expectedBar : otherBar
            if accepted.contains(where: { $0.canFire }) { bar *= settings.chordScale }
            accepted.append(Accepted(key: best, strength: bestSal / bar, isExpected: isExpected[best],
                                     canFire: bestSal >= bar))
            removePartials(of: best)
        }
        return accepted
    }

    private func keySalience(_ k: Int) -> Float {
        var s: Float = 0
        residual.withUnsafeBufferPointer { r in
            for p in partials[k] {
                var m: Float = 0
                for b in p.lo...p.hi where r[b] > m { m = r[b] }
                s += p.weight * m
            }
        }
        return s
    }

    /// Salience from a key's odd partials only (1st, 3rd, 5th, 7th).
    private func oddSalience(_ k: Int) -> Float {
        var s: Float = 0
        for (j, p) in partials[k].enumerated() where j % 2 == 0 && j <= 6 {
            var m: Float = 0
            for b in p.lo...p.hi where residual[b] > m { m = residual[b] }
            s += p.weight * m
        }
        return s
    }

    /// Removes a key's share of the rise at its partials. Each partial is reduced by at most a
    /// smoothed estimate of the key's own partial amplitude, so a coinciding partial of another
    /// struck key (an octave or fifth above) keeps its surplus.
    private func removePartials(of k: Int) {
        let list = partials[k]
        let count = list.count
        for (j, p) in list.enumerated() {
            var m: Float = 0
            for b in p.lo...p.hi where residual[b] > m { m = residual[b] }
            amps[j] = m
        }
        for (j, p) in list.enumerated() {
            let a = amps[j]
            if a <= 0 { continue }
            var sum = a, n: Float = 1
            if j > 0 { sum += amps[j - 1]; n += 1 }
            if j + 1 < count { sum += amps[j + 1]; n += 1 }
            let amount = min(a, settings.smoothFactor * sum / n)
            let keep = 1 - amount / a
            let lo = max(1, p.lo - 2), hi = min(binCount - 1, p.hi + 2)
            for b in lo...hi { residual[b] *= keep }
        }
    }

    // MARK: - Level (autoLevel)

    /// A key just fired (blind, or expected): its level sample is its highest salience over the
    /// next `levelPeakHops` hops. A sample still being taken for the same key ends here.
    private func startLevelSample(of k: Int) {
        if levelDue[k] >= 0 { addLevelSample(levelPeak[k]) }
        levelPeak[k] = 0
        levelDue[k] = hopIndex + settings.levelPeakHops
    }

    /// Follows the keys whose level sample is being taken; ends the samples that are due.
    private func measureLevel() {
        for k in 0..<keyCount where levelDue[k] >= 0 {
            levelPeak[k] = max(levelPeak[k], initialSalience[k])
            if hopIndex >= levelDue[k] {
                addLevelSample(levelPeak[k])
                levelDue[k] = -1
            }
        }
    }

    /// Adds one note's peak salience to the window and, once `levelMinNotes` samples are in, sets
    /// the level to the window's `levelQuantile` (linear between neighbouring samples).
    private func addLevelSample(_ peak: Float) {
        guard peak > 0 else { return }
        let x = logf(peak / settings.levelReference)
        let size = max(1, settings.levelWindowNotes)
        if levelWindow.count < size {
            levelWindow.append(x)
        } else {
            levelWindow[levelNotes % size] = x
        }
        if !levelArrivals.isEmpty { levelArrivals[levelNotes % levelArrivals.count] = hopIndex }
        levelNotes += 1
        guard levelNotes >= settings.levelMinNotes else { return }
        let sorted = levelWindow.sorted()
        let position = settings.levelQuantile * Float(sorted.count - 1)
        let low = min(max(Int(position.rounded(.down)), 0), sorted.count - 1)
        let high = min(low + 1, sorted.count - 1)
        levelEstimate = sorted[low] + (position - Float(low)) * (sorted[high] - sorted[low])
    }

    /// Sets the bar for the next hop from the level. It may be lowered (the level turned up) only
    /// while the last `levelBoostNotes` samples all arrived within `levelBoostSeconds`.
    private func updateLevelScale() {
        let playing = levelArrivals.isEmpty
            || levelArrivals[levelNotes % levelArrivals.count] > hopIndex - levelBoostHops
        levelScale = PianoListener.barScale(estimate: levelEstimate, settings: settings, mayTurnUp: playing)
    }

    /// The bar multiplier for a level estimate (ln of salience relative to the reference).
    /// Salience grows as amplitude^compression, so the estimate in dB of input amplitude is
    /// 20 log10(e) x estimate / compression. Below `levelDeadbandDb` nothing is corrected, from
    /// `levelFullDb` on all of it, in between the correction ramps from none to full. With
    /// `mayTurnUp` false a quiet estimate leaves the bar as it is.
    static func barScale(estimate: Float, settings: ListenerSettings, mayTurnUp: Bool) -> Float {
        let c = Double(settings.compression)
        let errorDb = Double(estimate) * 20 / log(10) / c
        let size = abs(errorDb)
        let d0 = settings.levelDeadbandDb, d1 = settings.levelFullDb
        var correction: Double
        if size <= d0 {
            correction = 0
        } else if size >= d1 || d1 <= d0 {
            correction = size
        } else {
            correction = (size - d0) * d1 / (d1 - d0)
        }
        if errorDb < 0 {
            correction = mayTurnUp ? -min(correction, settings.maxLevelBoostDb) : 0
        } else {
            correction = min(correction, settings.maxLevelCutDb)
        }
        return Float(pow(10, correction * c / 20))
    }
}
