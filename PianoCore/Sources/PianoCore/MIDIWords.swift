import Foundation

/// A key going down or up on a MIDI keyboard, by MIDI note number (60 = middle C).
public enum MIDIKeyEvent: Sendable, Equatable {
    case down(Int)
    case up(Int)
}

/// MIDI 1.0 messages in Universal MIDI Packet form (the 32-bit words CoreMIDI uses since
/// iOS 14): reading key presses out of them and building the messages the app sends.
/// Pure functions, so they can be checked without a piano or CoreMIDI.
///
/// A MIDI 1.0 channel-voice message is one word:
/// bits 31-28 message type (2), 27-24 group, 23-20 status (8 = note off, 9 = note on,
/// 11 = controller), 19-16 channel (0 = channel 1), 15-8 note or controller number,
/// 7-0 velocity or controller value.
public enum MIDIWords: Sendable {
    /// The controller number for "all notes off".
    public static let allNotesOffController = 123

    // MARK: Reading

    /// The key presses in `words`, in order. Note on with velocity above 0 is a key going down;
    /// note off, or note on with velocity 0, is a key going up. Any channel and group count.
    /// Every other message (controllers, pitch bend, system messages, MIDI 2.0 messages, ...)
    /// is skipped by its length, so a later word of a longer message is never misread.
    public static func keyEvents(from words: [UInt32]) -> [MIDIKeyEvent] {
        channelVoiceBytes(from: words).compactMap { bytes in
            let kind = bytes[0] & 0xF0
            let note = Int(bytes[1])
            switch kind {
            case 0x90:
                return bytes[2] > 0 ? .down(note) : .up(note)
            case 0x80:
                return .up(note)
            default:
                return nil
            }
        }
    }

    /// Every MIDI 1.0 channel-voice message in `words` as its three MIDI 1.0 bytes
    /// (status with channel, data 1, data 2), in order. Other messages are skipped.
    public static func channelVoiceBytes(from words: [UInt32]) -> [[UInt8]] {
        var messages: [[UInt8]] = []
        var index = 0
        while index < words.count {
            let word = words[index]
            let type = word >> 28
            if type == 0x2 {
                messages.append([
                    UInt8(truncatingIfNeeded: word >> 16),
                    UInt8(truncatingIfNeeded: word >> 8) & 0x7F,
                    UInt8(truncatingIfNeeded: word) & 0x7F,
                ])
            }
            index += wordCount(ofMessageType: type)
        }
        return messages
    }

    /// How many 32-bit words a Universal MIDI Packet of this message type takes.
    static func wordCount(ofMessageType type: UInt32) -> Int {
        switch type {
        case 0x0, 0x1, 0x2, 0x6, 0x7: return 1
        case 0x3, 0x4, 0x8, 0x9, 0xA: return 2
        case 0xB, 0xC: return 3
        default: return 4
        }
    }

    // MARK: Building (channel 1, group 0)

    /// Note on. `midi` is kept to 0...127 and `velocity` to 1...127, so a note on is never
    /// read as a note off.
    public static func noteOn(midi: Int, velocity: Int) -> [UInt32] {
        [channelVoice(status: 0x9, data1: midi, data2: min(max(velocity, 1), 127))]
    }

    /// Note off with release velocity 0. `midi` is kept to 0...127.
    public static func noteOff(midi: Int) -> [UInt32] {
        [channelVoice(status: 0x8, data1: midi, data2: 0)]
    }

    /// Controller 123 ("all notes off") with value 0.
    public static func allNotesOff() -> [UInt32] {
        [channelVoice(status: 0xB, data1: allNotesOffController, data2: 0)]
    }

    private static func channelVoice(status: UInt32, data1: Int, data2: Int) -> UInt32 {
        let first = UInt32(min(max(data1, 0), 127))
        let second = UInt32(min(max(data2, 0), 127))
        return 0x2000_0000 | (status << 20) | (first << 8) | second
    }
}
