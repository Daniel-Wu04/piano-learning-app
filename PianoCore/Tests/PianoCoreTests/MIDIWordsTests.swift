import Testing
import PianoCore

/// Words are written out by hand here (not with the builders), so the reading and the building
/// are checked against the Universal MIDI Packet layout, not against each other.
/// MIDI 1.0 channel voice: 0x2 | group | status | channel | data 1 | data 2.
@Suite("MIDI words")
struct MIDIWordsTests {
    // MARK: Reading

    @Test func noteOnWithVelocityIsAKeyGoingDown() {
        // Note on, channel 1, note 60, velocity 100.
        #expect(MIDIWords.keyEvents(from: [0x2090_3C64]) == [.down(60)])
    }

    @Test func noteOnWithVelocityZeroIsAKeyGoingUp() {
        #expect(MIDIWords.keyEvents(from: [0x2090_3C00]) == [.up(60)])
    }

    @Test func noteOffIsAKeyGoingUp() {
        // Note off, channel 1, note 60, release velocity 64.
        #expect(MIDIWords.keyEvents(from: [0x2080_3C40]) == [.up(60)])
    }

    @Test func channelsOtherThanOneAndOtherGroupsCount() {
        let words: [UInt32] = [
            0x2091_4050, // note on, channel 2, note 64
            0x2099_2A50, // note on, channel 10, note 42
            0x209F_4850, // note on, channel 16, note 72
            0x238F_4800, // note off, group 4, channel 16, note 72
        ]
        #expect(MIDIWords.keyEvents(from: words) == [.down(64), .down(42), .down(72), .up(72)])
    }

    @Test func severalMessagesInOneWordListKeepTheirOrder() {
        let words: [UInt32] = [
            0x2090_3C50, // on 60
            0x2090_4050, // on 64
            0x2080_3C00, // off 60
            0x2090_4300, // on 67 velocity 0 = up
            0x2080_4000, // off 64
        ]
        #expect(MIDIWords.keyEvents(from: words) == [.down(60), .down(64), .up(60), .up(67), .up(64)])
    }

    @Test func nonNoteMessagesAreIgnored() {
        let words: [UInt32] = [
            0x20B0_407F, // controller 64 (sustain pedal) on
            0x20B0_7B00, // controller 123 (all notes off)
            0x20E0_0040, // pitch bend, centre
            0x20C0_0500, // program change 5
            0x20D0_4000, // channel pressure
            0x20A0_3C40, // polyphonic key pressure on note 60
            0x10F8_0000, // system real time: timing clock
            0x10FE_0000, // system real time: active sensing
            0x0000_0000, // utility: no-op
        ]
        #expect(MIDIWords.keyEvents(from: words).isEmpty)
    }

    @Test func longerMessagesAreSkippedWhole() {
        let words: [UInt32] = [
            // MIDI 2.0 note on (2 words); its second word happens to look like a MIDI 1.0 note on.
            0x4090_3C00, 0x2090_3C64,
            // System exclusive, 7-bit data (2 words).
            0x3016_7E7F, 0x2090_4064,
            // Flex data (4 words).
            0xD010_0000, 0x2090_4164, 0x2090_4264, 0x2090_4364,
            // A real MIDI 1.0 note after them is still read.
            0x2090_4850,
        ]
        #expect(MIDIWords.keyEvents(from: words) == [.down(72)])
    }

    @Test func emptyAndCutShortListsGiveNothing() {
        #expect(MIDIWords.keyEvents(from: []).isEmpty)
        // A two-word message whose second word is missing.
        #expect(MIDIWords.keyEvents(from: [0x4090_3C00]).isEmpty)
    }

    @Test func channelVoiceBytesAreTheMIDI1Bytes() {
        let words: [UInt32] = [0x2093_3C64, 0x10F8_0000, 0x20B0_407F]
        #expect(MIDIWords.channelVoiceBytes(from: words) == [[0x93, 60, 100], [0xB0, 64, 127]])
    }

    // MARK: Building

    @Test func builtWordsAreChannelOneGroupZero() {
        #expect(MIDIWords.noteOn(midi: 60, velocity: 80) == [0x2090_3C50])
        #expect(MIDIWords.noteOff(midi: 60) == [0x2080_3C00])
        #expect(MIDIWords.allNotesOff() == [0x20B0_7B00])
    }

    @Test func builtNoteOnDecodesBack() {
        let words = MIDIWords.noteOn(midi: 72, velocity: 80)
        #expect(MIDIWords.channelVoiceBytes(from: words) == [[0x90, 72, 80]])
        #expect(MIDIWords.keyEvents(from: words) == [.down(72)])
    }

    @Test func builtNoteOffDecodesBack() {
        let words = MIDIWords.noteOff(midi: 72)
        #expect(MIDIWords.channelVoiceBytes(from: words) == [[0x80, 72, 0]])
        #expect(MIDIWords.keyEvents(from: words) == [.up(72)])
    }

    @Test func builtAllNotesOffDecodesBack() {
        let words = MIDIWords.allNotesOff()
        #expect(MIDIWords.channelVoiceBytes(from: words) == [[0xB0, 123, 0]])
        #expect(MIDIWords.keyEvents(from: words).isEmpty)
    }

    @Test func buildingKeepsValuesInRange() {
        // A note on is never sent with velocity 0, which would read as a note off.
        #expect(MIDIWords.channelVoiceBytes(from: MIDIWords.noteOn(midi: 200, velocity: 0)) == [[0x90, 127, 1]])
        #expect(MIDIWords.channelVoiceBytes(from: MIDIWords.noteOn(midi: -5, velocity: 300)) == [[0x90, 0, 127]])
        #expect(MIDIWords.channelVoiceBytes(from: MIDIWords.noteOff(midi: 128)) == [[0x80, 127, 0]])
    }
}
