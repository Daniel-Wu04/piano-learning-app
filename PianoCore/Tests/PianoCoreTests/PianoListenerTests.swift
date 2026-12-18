import Foundation
import Testing
import PianoCore

// Synthetic sound, 44 100 Hz mono, no audio files. A synthetic tone is easier than a piano: these
// tests guard the plumbing; the study's harness measures the hearing. Audio is kept short because
// a debug build listens at about a sixth of real time.

private let rate = 44100.0

/// Amplitudes (of the fundamental) of synthetic notes. A note of `loud` is measured at about the
/// reference level of autoLevel; `clear` is heard blind at the reference level; `soft` is heard
/// at the reference level but not 12 dB below it; `faint` is heard only when its key is expected.
private let loud = 0.05
private let clear = 0.03
private let soft = 0.018
private let faint = 0.003

private func silence(_ seconds: Double) -> [Float] {
    [Float](repeating: 0, count: Int(seconds * rate))
}

/// A struck note added into `audio` from `start` seconds: partials 1...8 (the fundamental and its
/// whole-number multiples) of amplitude `amplitude / h`, partial h decaying with time constant
/// 0.4 s / h, a 2 ms attack, and a 10 ms release ending `length` seconds after the start.
private func strike(_ midi: Int, at start: Double, _ amplitude: Double, length: Double = 0.5,
                    into audio: inout [Float]) {
    let first = Int((start * rate).rounded())
    let count = min(Int(length * rate), audio.count - first)
    guard count > 0 else { return }
    let f0 = 440 * pow(2, Double(midi - 69) / 12)
    var note = [Double](repeating: 0, count: count)
    for h in 1...8 {
        let w = 2 * Double.pi * Double(h) * f0 / rate
        guard w < 0.9 * Double.pi else { break }
        // a r^n sin(w n), by the two-term recurrence y[n+1] = 2 r cos(w) y[n] - r^2 y[n-1].
        let r = exp(-Double(h) / (0.4 * rate))
        let c1 = 2 * r * cos(w), c2 = r * r
        let a = amplitude / Double(h)
        var y1 = 0.0
        var y2 = -a * sin(w) / r
        for n in 0..<count {
            note[n] += y1
            let y = c1 * y1 - c2 * y2
            y2 = y1
            y1 = y
        }
    }
    let attack = Int(0.002 * rate), release = Int(0.010 * rate)
    for n in 0..<count {
        var gain = 1.0
        if n < attack { gain = Double(n) / Double(attack) }
        if count - n < release { gain = min(gain, Double(count - n) / Double(release)) }
        audio[first + n] += Float(note[n] * gain)
    }
}

/// White noise from a seeded generator, at the given RMS.
private func steadyNoise(_ seconds: Double, rms: Float, seed: UInt64) -> [Float] {
    var state = seed
    let scale = rms * Float(3).squareRoot()   // uniform on [-1, 1] has RMS 1 / sqrt(3)
    return (0..<Int(seconds * rate)).map { _ in
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return (Float(state >> 40) / Float(1 << 24) * 2 - 1) * scale
    }
}

/// Feeds `audio` to a new listener in blocks of `block` samples.
private func listen(_ audio: [Float], block: Int = 512, expected: Set<Int>? = nil,
                    autoLevel: Bool = true) -> [HeardKey] {
    var settings = ListenerSettings(sampleRate: rate)
    settings.autoLevel = autoLevel
    let listener = PianoListener(settings: settings)
    listener.setExpected(expected)
    var heard: [HeardKey] = []
    var start = 0
    while start < audio.count {
        let end = min(start + block, audio.count)
        heard += listener.process(Array(audio[start..<end]))
        start = end
    }
    return heard
}

/// Feeds `audio` to a new listener in 512-sample blocks, expecting `first` in the blocks that start
/// before `switchAt` seconds and `second` in the rest.
private func listen(_ audio: [Float], expecting first: Set<Int>?, until switchAt: Double,
                    then second: Set<Int>?) -> [HeardKey] {
    let listener = PianoListener(settings: ListenerSettings(sampleRate: rate))
    let switchSample = Int(switchAt * rate)
    var heard: [HeardKey] = []
    var start = 0
    while start < audio.count {
        let end = min(start + 512, audio.count)
        listener.setExpected(start < switchSample ? first : second)
        heard += listener.process(Array(audio[start..<end]))
        start = end
    }
    return heard
}

/// 0.7 s: three notes 12 dB louder than `loud` (60, 64, 67), then two `clear` notes (62, 65) from
/// 0.42 s. Taken as the piano, the loud notes turn the level down by about 13 dB by 0.33 s, and
/// the quiet notes are then missed by about 4 dB; at the reference level they clear the bar for an
/// unexpected key by about 4 dB.
private func loudThenQuietPhrase() -> [Float] {
    var audio = silence(0.7)
    for (key, at) in [(60, 0.05), (64, 0.13), (67, 0.21)] { strike(key, at: at, 4 * loud, into: &audio) }
    for (key, at) in [(62, 0.42), (65, 0.52)] { strike(key, at: at, clear, into: &audio) }
    return audio
}

/// The loud major thirds that open `levelPhrase`, 0.07 s apart; each key is heard even 12 dB down
/// before the level is known.
private let openingPairs: [(Int, Int)] = [(60, 64), (62, 66), (65, 69), (67, 71)]

/// 0.75 s: loud major thirds (`pairs` of them, up to four), with `single` the lower key of the next
/// pair alone, then two soft notes (59 at 0.45 s, 57 at 0.55 s). At the reference level every key is heard. 12 dB down
/// the soft notes are heard only once the level has been turned up, and autoLevel turns it up only
/// after 8 level samples (fired keys) in the last 10 s: the four pairs give 8, three pairs and a
/// single give 7.
private func levelPhrase(pairs: Int = 4, single: Bool = false) -> [Float] {
    var audio = silence(0.75)
    for (i, pair) in openingPairs.prefix(pairs).enumerated() {
        strike(pair.0, at: 0.05 + 0.07 * Double(i), loud, into: &audio)
        strike(pair.1, at: 0.05 + 0.07 * Double(i), loud, into: &audio)
    }
    if single { strike(openingPairs[pairs].0, at: 0.05 + 0.07 * Double(pairs), loud, into: &audio) }
    strike(59, at: 0.45, soft, into: &audio)
    strike(57, at: 0.55, soft, into: &audio)
    return audio
}

private func scaled(_ audio: [Float], _ gain: Float) -> [Float] {
    audio.map { $0 * gain }
}

@Suite("Hearing keys in microphone samples")
struct PianoListenerTests {
    @Test func aSingleNoteIsHeardAsItsKeyOnce() {
        for key in [36, 60, 96] {
            var audio = silence(0.5)
            strike(key, at: 0.1, clear, into: &audio)
            let heard = listen(audio)
            #expect(heard.map(\.midi) == [key], "key \(key): \(heard.map(\.midi))")
            // Decided a few hops after the strike, on the listener's own sample clock.
            if let time = heard.first?.time { #expect(time > 0.1 && time < 0.25, "key \(key) at \(time) s") }
        }
    }

    @Test func twoNotesStruckTogetherAreBothHeard() {
        for pair in [[60, 64], [52, 67]] {
            var audio = silence(0.5)
            for key in pair { strike(key, at: 0.1, clear, into: &audio) }
            let heard = listen(audio)
            #expect(heard.map(\.midi).sorted() == pair, "\(pair): \(heard.map(\.midi))")
        }
    }

    @Test func theSameNoteStruckAgainHalfASecondLaterIsHeardTwice() {
        var audio = silence(0.85)
        strike(60, at: 0.1, clear, into: &audio)
        strike(60, at: 0.6, clear, into: &audio)
        let heard = listen(audio)
        #expect(heard.map(\.midi) == [60, 60])
        if heard.count == 2 { #expect(abs(heard[1].time - heard[0].time - 0.5) < 0.03) }
    }

    @Test func silenceAndSteadyNoiseGiveNoKey() {
        #expect(listen(silence(0.5)).isEmpty)
        // White noise 15 dB below the study's piano level (RMS 0.0211 of full scale), and at it.
        for (db, seed) in [(15.0, UInt64(1)), (0.0, UInt64(2))] {
            let noise = steadyNoise(0.7, rms: 0.0211 * Float(pow(10, -db / 20)), seed: seed)
            #expect(listen(noise).isEmpty, "\(db) dB below")
        }
    }

    @Test func theOutputDoesNotDependOnTheBlockSizeAndRepeats() {
        // 12 dB down, so autoLevel turns the level up while the phrase plays.
        let audio = scaled(levelPhrase(), 0.25)
        let reference = listen(audio, block: 512)
        #expect(reference.count == 10)
        #expect(listen(audio, block: 333) == reference)
        #expect(listen(audio, block: 1024) == reference)
        #expect(listen(audio, block: 512) == reference)
    }

    @Test func aFaintNoteIsHeardWhenItsKeyIsExpected() {
        var audio = silence(0.45)
        strike(64, at: 0.1, faint, into: &audio)
        #expect(listen(audio).isEmpty)
        let heard = listen(audio, expected: [64])
        #expect(heard.map(\.midi) == [64])
        #expect(heard.first?.expected == true)
        // A key heard while another is expected says it was not expected.
        var other = silence(0.45)
        strike(64, at: 0.1, loud, into: &other)
        let unexpected = listen(other, expected: [60])
        #expect(unexpected.map(\.midi) == [64])
        #expect(unexpected.first?.expected == false)
    }

    @Test func autoLevelHearsAQuietOrALoudPhraseAsAtTheReference() {
        let phrase = levelPhrase()
        // Sorted: two keys decided in the same hop at one level can fall in neighbouring hops at another.
        let keys = { (gain: Float, autoLevel: Bool) in listen(scaled(phrase, gain), autoLevel: autoLevel).map(\.midi).sorted() }
        let reference = keys(1, true)
        #expect(reference == [57, 59, 60, 62, 64, 65, 66, 67, 69, 71])
        #expect(keys(0.25, true) == reference)     // -12 dB: turned up after the 8 opening keys
        #expect(keys(2, true) == reference)        // +6 dB: turned down
        // The break-it proof: with a fixed bar the phrase 12 dB down is heard differently (its soft
        // notes are lost), so a level adaptation that did nothing would fail the -12 dB check above.
        #expect(keys(0.25, false) != reference)
    }

    @Test func sparseWeakFiresNeverLowerTheBar() {
        // The level is turned up only while at least 8 level samples arrived in the last 10 s, so
        // weak fires a few a minute (at most a few in any 10 s) never lower the bar. The hardest
        // sparse case is 7 of them in a row: here the phrase's 7 opening keys, 12 dB down, read the
        // level as about 11 dB quiet, yet the soft notes after them stay unheard; with the 8th
        // opening key the level is turned up and they are heard.
        let seven = listen(scaled(levelPhrase(pairs: 3, single: true), 0.25)).map(\.midi)
        #expect(seven == [60, 64, 66, 62, 69, 65, 67], "\(seven)")
        let eight = listen(scaled(levelPhrase(pairs: 4), 0.25)).map(\.midi)
        #expect(eight.contains(59) && eight.contains(57), "\(eight)")
    }

    @Test func soundThatWasNotExpectedDoesNotMoveTheLevel() {
        let audio = loudThenQuietPhrase()
        let otherKey: Set<Int> = [70]
        // Expecting a key that is not sounding, or none (what the app sends while nothing is
        // judged): the loud notes are heard as unexpected keys but leave the level where it was,
        // so the quiet notes after them are heard as at the reference.
        for set in [otherKey, []] {
            let heard = listen(audio, expecting: set, until: 0.38, then: set)
            #expect(heard.map(\.midi) == [60, 64, 67, 62, 65], "expecting \(set): \(heard.map(\.midi))")
            #expect(heard.allSatisfy { !$0.expected })
        }
        // Expecting the loud notes: they are taken as the piano and the level follows them, so the
        // same quiet notes, judged against the same set as above, are missed.
        let adapted = listen(audio, expecting: [60, 64, 67], until: 0.38, then: otherKey)
        #expect(adapted.map(\.midi) == [60, 64, 67])
        #expect(adapted.allSatisfy { $0.expected })
    }
}
