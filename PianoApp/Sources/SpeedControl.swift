import SwiftUI
import PianoCore

/// The speed box of the top bar: one cut-corner box holding "−", the speed ("100%") and "+".
/// − and + move the speed in steps of 5 %, and stop at 25 % and 150 %. Tapping the speed opens the
/// speed popover under the box.
struct SpeedBox: View {
    let model: PracticeModel
    @Binding var open: BarDropdown?
    /// Width of the speed text, so the box keeps its size whatever the speed. With the ghost
    /// style's padding the button is 58 pt wide, the mockup's width.
    private static let valueWidth = 46.0

    private static let lowestPercent = Int((Settings.speedRange.lowerBound * 100).rounded())
    private static let highestPercent = Int((Settings.speedRange.upperBound * 100).rounded())

    var body: some View {
        let look = Theme.look
        let percent = model.speedPercent
        let isOpen = open == .speed
        HStack(spacing: 0) {
            BoxStepButton(symbol: "−", label: "Slower", identifier: "speed-down", isEnabled: percent > Self.lowestPercent) {
                step(by: -1)
            }

            Button {
                open = isOpen ? nil : .speed
            } label: {
                Text("\(percent)%")
                    .foregroundStyle(isOpen ? look.accent : look.text)
                    .frame(width: Self.valueWidth)
            }
            .buttonStyle(LookButtonStyle(kind: .ghost, isOpen: isOpen))
            .accessibilityLabel("\(percent)%")
            .accessibilityIdentifier("speed-value")

            BoxStepButton(symbol: "+", label: "Faster", identifier: "speed-up", isEnabled: percent < Self.highestPercent) {
                step(by: 1)
            }
        }
        // Never narrower than its content: the bar must fit as a whole, not squeeze the speed.
        .fixedSize()
        .background { CutCornerShape().fill(look.panel) }
        .overlay { CutCornerShape().strokeBorder(look.panelBorder, lineWidth: 1) }
        .overlay(alignment: .top) {
            if isOpen {
                SpeedPopover(model: model)
                    .fixedSize()
                    .offset(y: TopBarStyle.menuOffset)
            }
        }
    }

    /// − and + belong to the speed popover: they leave it open, and close any other dropdown.
    private func step(by steps: Int) {
        if open != .speed { open = nil }
        model.stepSpeed(by: steps)
    }
}

/// The popover under the speed box: a slider from 25 % to 150 % in steps of 5, its scale, and six
/// presets, the one equal to the speed drawn as selected. It stays open while they are used.
struct SpeedPopover: View {
    let model: PracticeModel
    static let width = 400.0
    static let presets = [40, 60, 80, 100, 120, 140]
    /// Percentages written under the slider.
    private static let scaleMarks = [25, 100, 150]
    private static let range = (Settings.speedRange.lowerBound * 100)...(Settings.speedRange.upperBound * 100)
    private static let step = Double(PracticeModel.speedStepPercent)
    private static let sliderHeight = 44.0
    private static let scaleHeight = 14.0
    private static let scaleSize = 12.0
    /// How far the slider's track ends sit inside its frame (half the system thumb).
    private static let thumbInset = 14.0
    /// `LookButtonStyle` pads 14 pt on each side; a sixth of the popover then leaves too little
    /// room for "100%", so the preset text takes 8 pt of that padding back on each side.
    private static let presetTextOutset = 8.0

    var body: some View {
        let look = Theme.look
        let percent = model.speedPercent
        DropdownBox(heading: "Speed", width: Self.width, padding: EdgeInsets(top: 12, leading: 14, bottom: 14, trailing: 14)) {
            Slider(
                value: Binding(
                    get: { Double(model.speedPercent) },
                    set: { value in model.setSpeed((value / Self.step).rounded() * Self.step / 100) }
                ),
                in: Self.range,
                step: Self.step
            )
            .tint(look.accent)
            .frame(height: Self.sliderHeight)
            .accessibilityLabel("Speed")
            .accessibilityValue("\(percent)%")
            .accessibilityIdentifier("speed-slider")

            scale

            HStack(spacing: 6) {
                ForEach(Self.presets, id: \.self) { preset in
                    presetButton(preset, isChosen: preset == percent)
                }
            }
            .padding(.top, 6)
        }
    }

    /// "25%", "100%" and "150%" under the slider, each under its place on the track.
    private var scale: some View {
        let look = Theme.look
        let low = Self.range.lowerBound
        let span = Self.range.upperBound - low
        return GeometryReader { geometry in
            let track = geometry.size.width - 2 * Self.thumbInset
            ForEach(Self.scaleMarks, id: \.self) { mark in
                Text("\(mark)%")
                    .position(x: Self.thumbInset + track * (Double(mark) - low) / span, y: geometry.size.height / 2)
            }
        }
        .frame(height: Self.scaleHeight)
        .font(look.body(Self.scaleSize))
        .foregroundStyle(look.mutedText)
    }

    private func presetButton(_ preset: Int, isChosen: Bool) -> some View {
        Button {
            model.setSpeed(Double(preset) / 100)
        } label: {
            Text("\(preset)%")
                .padding(.horizontal, -Self.presetTextOutset)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(LookButtonStyle(kind: isChosen ? .primary : .secondary))
        .accessibilityLabel("\(preset)%")
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .accessibilityIdentifier("speed-preset-\(preset)")
    }
}

/// "−" or "+" inside a cut-corner box (the speed box, the loop steppers): text only, at least
/// 44 x 44, dimmed when it cannot step further.
struct BoxStepButton: View {
    let symbol: String
    let label: String
    let identifier: String
    let isEnabled: Bool
    let action: () -> Void
    private static let symbolSize = 20.0

    var body: some View {
        let look = Theme.look
        Button(action: action) {
            Text(symbol)
                .font(look.body(Self.symbolSize))
                .foregroundStyle(look.text)
        }
        .buttonStyle(LookButtonStyle(kind: .ghost))
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : TopBarStyle.disabledOpacity)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}
