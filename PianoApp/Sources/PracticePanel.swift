import SwiftUI
import PianoCore

/// The Practice panel, opened by the Practice settings button of the top bar: Loop bars, Rewind on
/// mistakes, Rewind to, Sustain, Microphone (with a caption line saying what it does), Note letters
/// and Finger numbers, one 48 pt row each. The loop's
/// steppers, the rewind methods and the finger choices open inside the panel, one at a time. The
/// panel stays open while it is used.
struct PracticePanel: View {
    let model: PracticeModel
    static let width = 350.0

    /// What is open inside the panel.
    private enum Section {
        case loop
        case rewindMethod
        case fingers
    }

    @State private var expanded: Section?
    /// The loop steppers' bars; set from the loop that is on, or from the bar the song is in and the
    /// three after it, when they open.
    @State private var fromBar = 1
    @State private var toBar = 1

    /// The finger settings in the order the panel lists them.
    private static let fingerChoices: [FingerDisplay] = [.shifts, .always, .off]

    var body: some View {
        DropdownBox(heading: "Practice", width: Self.width) {
            labelledRow("Loop bars") { loopButton }
            if expanded == .loop {
                loopEditor
            }
            switchRow("Rewind on mistakes", identifier: "toggle-rewind", isOn: model.rewindOnMistakes) {
                model.setRewindOnMistakes($0)
                // The button is disabled with the switch off: its list must not stay open without it.
                if !$0, expanded == .rewindMethod { expanded = nil }
            }
            labelledRow("Rewind to") { rewindMethodButton }
            if expanded == .rewindMethod {
                rewindMethodOptions
            }
            switchRow("Sustain", identifier: "toggle-sustain", isOn: model.sustainAutoNotes) {
                model.setSustainAutoNotes($0)
            }
            switchRow("Microphone", identifier: "toggle-microphone", isOn: model.microphoneOn) {
                model.setMicrophoneOn($0)
            }
            microphoneCaption
            switchRow("Note letters", identifier: "toggle-letters", isOn: model.showNoteLetters) {
                model.setShowNoteLetters($0)
            }
            labelledRow("Finger numbers") { fingerButton }
            if expanded == .fingers {
                fingerOptions
            }
        }
        .onChange(of: fromBar) { _, newValue in
            // "To" never goes below "From".
            if toBar < newValue { toBar = newValue }
        }
    }

    // MARK: Rows

    /// A row's name: body face, upper case in this look, in the text colour.
    private func rowTitle(_ title: String) -> some View {
        let look = Theme.look
        return Text(look.label(title))
            .font(look.body(15))
            .tracking(look.labelTracking)
            .foregroundStyle(look.text)
            .lineLimit(1)
            .accessibilityLabel(title)
    }

    /// A row with its name on the left and `control` on the right.
    private func labelledRow(_ title: String, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: 8) {
            rowTitle(title)
            Spacer(minLength: 0)
            control()
        }
        // The control's ghost button pads its drawn box by 6 pt: 6 + 6 lines it up with the switches.
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(height: TopBarStyle.rowHeight)
    }

    /// A row that is one button, name on the left and a switch on the right: the whole row is the
    /// touch target. VoiceOver and the UI tests read the switch as the value "1" or "0".
    private func switchRow(_ title: String, identifier: String, isOn: Bool, set: @escaping (Bool) -> Void) -> some View {
        let look = Theme.look
        return Button {
            set(!isOn)
        } label: {
            HStack(spacing: 8) {
                Text(title)
                    .foregroundStyle(look.text)
                Spacer(minLength: 0)
                LookSwitch(isOn: isOn)
            }
            // With the ghost style's 6 pt, the name and the switch sit 12 pt from the panel's sides.
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(LookButtonStyle(kind: .ghost, height: TopBarStyle.rowHeight))
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "1" : "0")
        .accessibilityIdentifier(identifier)
    }

    // MARK: Microphone

    /// One line under the Microphone row: what the microphone does now. In the heading's muted
    /// colour and size, lined up with the row names.
    private var microphoneCaption: some View {
        let look = Theme.look
        let text = Self.caption(model.microphoneStatus)
        return Text(text)
            .font(look.body(TopBarStyle.headingSize))
            .foregroundStyle(look.mutedText)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(text)
            .accessibilityIdentifier("microphone-status")
    }

    private static func caption(_ status: MicrophoneStatus) -> String {
        switch status {
        case .off: return "Off"
        case .piano: return "Piano connected, not needed"
        case .asking: return "Waiting for permission"
        case .listening: return "Listening"
        case .denied: return "Not allowed. Turn it on in Settings, Piano"
        case .unavailable: return "No microphone found"
        case .noMicrophone: return "Not available here"
        }
    }

    // MARK: Loop

    private var loopButton: some View {
        let text = model.loopBars.map { "\($0.from)–\($0.to)" } ?? "Off"
        let isOpen = expanded == .loop
        return Button {
            if isOpen {
                expanded = nil
            } else {
                // The steppers start from the loop that is on, or from four bars starting at the bar
                // the song is in now.
                let loop: LoopBars
                if let on = model.loopBars {
                    loop = on
                } else {
                    let from = model.currentBar
                    loop = LoopBars(from: from, to: min(from + 3, max(model.lastBar, 1)))
                }
                fromBar = loop.from
                toBar = loop.to
                expanded = .loop
            }
        } label: {
            SmallDropdownLabel(text: text, isOpen: isOpen)
        }
        .buttonStyle(LookButtonStyle(kind: .ghost, isOpen: isOpen))
        .disabled(!model.canLoop)
        .opacity(model.canLoop ? 1 : TopBarStyle.disabledOpacity)
        .accessibilityLabel(text)
        .accessibilityIdentifier("loop-button")
    }

    /// "From bar" and "To bar" steppers, then "Loop this section" and "Loop off".
    private var loopEditor: some View {
        let lastBar = max(model.lastBar, 1)
        return VStack(spacing: 0) {
            labelledRow("From bar") {
                LookStepper(name: "From bar", identifier: "loop-from", value: fromBar, range: 1...lastBar) { fromBar = $0 }
                    .padding(.trailing, 6)
            }
            labelledRow("To bar") {
                LookStepper(name: "To bar", identifier: "loop-to", value: toBar, range: fromBar...max(lastBar, fromBar)) { toBar = $0 }
                    .padding(.trailing, 6)
            }
            HStack(spacing: 8) {
                Button {
                    model.setLoop(from: fromBar, to: toBar)
                    expanded = nil
                } label: {
                    Text("Loop this section")
                }
                .buttonStyle(LookButtonStyle(kind: .primary))
                .accessibilityLabel("Loop this section")
                .accessibilityIdentifier("loop-on")

                Button {
                    model.clearLoop()
                    expanded = nil
                } label: {
                    Text("Loop off")
                }
                .buttonStyle(LookButtonStyle(kind: .secondary))
                .disabled(model.loopBars == nil)
                .opacity(model.loopBars == nil ? TopBarStyle.disabledOpacity : 1)
                .accessibilityLabel("Loop off")
                .accessibilityIdentifier("loop-off")

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
        }
    }

    // MARK: Rewind to

    private var rewindMethodButton: some View {
        let text = Self.label(model.rewindMethod)
        let isOpen = expanded == .rewindMethod
        return Button {
            expanded = isOpen ? nil : .rewindMethod
        } label: {
            SmallDropdownLabel(text: text, isOpen: isOpen)
        }
        .buttonStyle(LookButtonStyle(kind: .ghost, isOpen: isOpen))
        .disabled(!model.rewindOnMistakes)
        .opacity(model.rewindOnMistakes ? 1 : TopBarStyle.disabledOpacity)
        .accessibilityLabel(text)
        .accessibilityIdentifier("rewind-method")
    }

    private var rewindMethodOptions: some View {
        VStack(spacing: 2) {
            ForEach(RewindMethod.allCases, id: \.self) { choice in
                DropdownOption(
                    label: Self.label(choice),
                    identifier: "rewind-\(choice.rawValue)",
                    isChosen: model.rewindMethod == choice
                ) {
                    model.setRewindMethod(choice)
                    expanded = nil
                }
            }
        }
    }

    private static func label(_ method: RewindMethod) -> String {
        switch method {
        case .twoNotesBack: return "2 notes back"
        case .barStart: return "Bar start"
        case .lastLongNote: return "Last long note"
        case .fiveSeconds: return "5 seconds"
        }
    }

    // MARK: Finger numbers

    private var fingerButton: some View {
        let text = Self.label(model.fingerDisplay)
        let isOpen = expanded == .fingers
        return Button {
            expanded = isOpen ? nil : .fingers
        } label: {
            SmallDropdownLabel(text: text, isOpen: isOpen)
        }
        .buttonStyle(LookButtonStyle(kind: .ghost, isOpen: isOpen))
        .accessibilityLabel(text)
        .accessibilityIdentifier("finger-mode")
    }

    private var fingerOptions: some View {
        VStack(spacing: 2) {
            ForEach(Self.fingerChoices, id: \.self) { choice in
                DropdownOption(
                    label: Self.label(choice),
                    identifier: "fingers-\(choice.rawValue)",
                    isChosen: model.fingerDisplay == choice
                ) {
                    model.setFingerDisplay(choice)
                    expanded = nil
                }
            }
        }
    }

    private static func label(_ display: FingerDisplay) -> String {
        switch display {
        case .shifts: return "At hand shifts"
        case .always: return "Always"
        case .off: return "Off"
        }
    }
}

/// An on/off switch in the look: a 52 x 30 cut-corner box with a square knob. Off: the panel fill
/// with a muted knob on the left; on: the accent fill with a dark knob on the right. It only draws;
/// the row around it is the button.
struct LookSwitch: View {
    let isOn: Bool
    private static let width = 52.0
    private static let height = 30.0
    private static let knob = 22.0
    /// Space between the knob and the box's edge.
    private static let knobInset = 4.0
    /// A smaller cut than the look's 9 pt, so the knob's corner stays inside the box.
    private static let cut = 6.0

    var body: some View {
        let look = Theme.look
        ZStack(alignment: isOn ? .trailing : .leading) {
            CutCornerShape(cut: Self.cut)
                .fill(isOn ? look.accent : look.panel)
            CutCornerShape(cut: Self.cut)
                .strokeBorder(isOn ? look.accent : look.panelBorder, lineWidth: 1)
            Rectangle()
                .fill(isOn ? look.onAccent : look.mutedText)
                .frame(width: Self.knob, height: Self.knob)
                .padding(Self.knobInset)
        }
        .frame(width: Self.width, height: Self.height)
        .accessibilityHidden(true)
    }
}

/// "−", the number and "+" in one cut-corner box, for a whole number within `range`.
/// Identifiers: `<identifier>-down`, `<identifier>-value` (its label is the number) and `<identifier>-up`.
struct LookStepper: View {
    /// What the number is, for VoiceOver ("From bar").
    let name: String
    let identifier: String
    let value: Int
    let range: ClosedRange<Int>
    let set: (Int) -> Void
    private static let valueWidth = 34.0

    var body: some View {
        let look = Theme.look
        HStack(spacing: 0) {
            BoxStepButton(symbol: "−", label: "\(name) down", identifier: "\(identifier)-down", isEnabled: value > range.lowerBound) {
                set(value - 1)
            }
            Text("\(value)")
                .font(look.body(15))
                .foregroundStyle(look.text)
                .frame(width: Self.valueWidth)
                .accessibilityLabel("\(value)")
                .accessibilityIdentifier("\(identifier)-value")
            BoxStepButton(symbol: "+", label: "\(name) up", identifier: "\(identifier)-up", isEnabled: value < range.upperBound) {
                set(value + 1)
            }
        }
        .background { CutCornerShape().fill(look.panel) }
        .overlay { CutCornerShape().strokeBorder(look.panelBorder, lineWidth: 1) }
    }
}
