import DesignSystem
import Foundation
import PlaybackEngine
import Player
import SwiftUI

struct EqualizerView: View {
    @Environment(PlayerController.self) private var player
    @State private var draft: EqualizerSettings?
    @State private var isEditing = false
    @State private var updates = SettingsUpdateDebouncer()

    private var equalizer: EqualizerSettings { draft ?? player.equalizerState.curve }
    private var isEnabled: Bool { player.equalizerState.isEnabled }

    var body: some View {
        EqualizerContent(
            equalizer: Binding(get: { equalizer }, set: { setEqualizer($0) }),
            isEnabled: Binding(get: { isEnabled }, set: { setEnabled($0) }),
            selectPreset: selectPreset,
            onEditingChanged: { editing in
                isEditing = editing
                if !editing { updates.flush() }
            }
        )
        .onAppear {
            draft = player.equalizerState.curve
        }
        .onChange(of: player.equalizerState) { _, value in
            if !isEditing && !updates.hasPendingUpdate {
                draft = value.curve
            }
        }
        .onChange(of: player.accountId) { _, _ in
            updates.cancel()
            isEditing = false
            draft = player.equalizerState.curve
        }
        .onDisappear { updates.flush() }
    }

    private func setEqualizer(_ value: EqualizerSettings) {
        draft = value
        updates.schedule { applyEqualizer() }
    }

    private func selectPreset(_ preset: EqualizerSettings.Preset) {
        updates.cancel()
        var value = EqualizerSettings.preset(preset)
        if preset == .custom, let saved = player.equalizerState.customCurve {
            value = saved
            value.preset = .custom
        }
        draft = value
        applyEqualizer()
    }

    private func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        updates.cancel()
        var state = player.equalizerState
        state.curve = equalizer
        state.isEnabled = enabled
        player.update(equalizer: state)
    }

    private func applyEqualizer() {
        var state = player.equalizerState
        state.curve = equalizer
        guard state != player.equalizerState else { return }
        player.update(equalizer: state)
    }
}

private struct EqualizerContent: View {
    @Binding var equalizer: EqualizerSettings
    @Binding var isEnabled: Bool
    let selectPreset: (EqualizerSettings.Preset) -> Void
    let onEditingChanged: (Bool) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var chipFontSize: CGFloat = 14
    @ScaledMetric(relativeTo: .caption2) private var scaleFontSize: CGFloat = 11
    @ScaledMetric(relativeTo: .caption2) private var frequencyFontSize: CGFloat = 10

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                BrowseContentTitle(title: String(localized: "Equalizer"))
                enabledToggle
                    .padding(.horizontal, 16)
                    // The bands and the preamp below fit an iPad's sheet without scrolling only under a plain row.
                    .padding(.vertical, ThisDevice.isPad ? 1 : 16)
                    .settingsSurface(cornerRadius: SongbirdRadius.card)
                VStack(alignment: .leading, spacing: 16) {
                    presetChips
                    bands
                    preamp
                    Text(SettingsFormatting.presetDescription(equalizer.preset))
                        .font(.footnote)
                        .foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                }
                .disabled(!isEnabled)
                .opacity(isEnabled ? 1 : 0.5)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
            .padReadingWidth()
        }
        .phoneLandscapeReadingWidth()
        .settingsTheme()
        .navigationTitle("Equalizer")
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
    }

    private var enabledToggle: some View {
        Toggle("On", isOn: $isEnabled)
            .toggleStyle(.switch)
            .frame(minHeight: 44)
            .accessibilityLabel("Equalizer")
    }

    private var presetChips: some View {
        PresetChipLayout(rowSpacing: dynamicTypeSize.isAccessibilitySize ? 8 : 0) {
            ForEach(EqualizerSettings.Preset.allCases, id: \.self) { preset in
                let selected = equalizer.preset == preset
                Button {
                    selectPreset(preset)
                } label: {
                    Text(SettingsFormatting.presetName(preset))
                        .font(.system(size: chipFontSize, weight: selected ? .bold : .semibold))
                        .foregroundStyle(selected ? SongbirdColor.onAccent : .white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .frame(minHeight: 36)
                        .background {
                            if selected { Capsule().fill(SongbirdColor.accent) }
                        }
                        .settingsSurface(cornerRadius: SongbirdRadius.card, usesGlass: false)
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(SettingsFormatting.presetName(preset))
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
    }

    @ViewBuilder
    private var bands: some View {
        if dynamicTypeSize.isAccessibilitySize {
            let minimumBandWidth = max(44, frequencyFontSize * 2)
            HStack(alignment: .top, spacing: 0) {
                bandScale(width: max(28, scaleFontSize * 2.5))
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: minimumBandWidth), spacing: 0)],
                    spacing: 24
                ) {
                    ForEach(EqualizerSettings.frequencies.indices, id: \.self) { index in
                        VStack(spacing: 8) {
                            EqualizerBandSlider(
                                value: bandBinding(index),
                                frequency: EqualizerSettings.frequencies[index],
                                onEditingChanged: onEditingChanged
                            )
                            .frame(minWidth: 44, minHeight: 300, maxHeight: 300)
                            Text(SettingsFormatting.frequency(EqualizerSettings.frequencies[index]))
                                .font(.system(size: frequencyFontSize))
                                .foregroundStyle(.secondaryText)
                                .fixedSize()
                                .accessibilityHidden(true)
                        }
                    }
                }
                .frame(maxWidth: minimumBandWidth * 5, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 16)
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            .settingsSurface()
        } else {
            compactBands
        }
    }

    private var compactBands: some View {
        GeometryReader { geometry in
            let scaleWidth = max(28, scaleFontSize * 2.5)
            // Every band fits the card where there is room for a thumb between them (the last
            // bands ran off the card's edge, which read as broken); only a narrow card scrolls sideways.
            let fitted = (geometry.size.width - scaleWidth) / CGFloat(EqualizerSettings.frequencies.count)
            let bandWidth = fitted >= 26 ? fitted : 44
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 0) {
                    bandScale(width: scaleWidth)
                    ForEach(EqualizerSettings.frequencies.indices, id: \.self) { index in
                        VStack(spacing: 8) {
                            EqualizerBandSlider(
                                value: bandBinding(index),
                                frequency: EqualizerSettings.frequencies[index],
                                onEditingChanged: onEditingChanged
                            )
                            .frame(width: bandWidth, height: 300)
                            Text(SettingsFormatting.frequency(EqualizerSettings.frequencies[index]))
                                .font(.system(size: frequencyFontSize))
                                .foregroundStyle(.secondaryText)
                                .fixedSize()
                                .accessibilityHidden(true)
                        }
                        .frame(width: bandWidth)
                    }
                }
            }
            .scrollClipDisabled()
        }
        .frame(height: 308 + frequencyFontSize * 1.5)
        .padding(.top, 16)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .settingsSurface()
    }

    private func bandScale(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("+12")
            Spacer(minLength: 0)
            Text("0")
            Spacer(minLength: 0)
            Text("−12")
        }
        .font(.system(size: scaleFontSize))
        .foregroundStyle(.secondaryText)
        .padding(.vertical, 4)
        .frame(width: width, height: 300, alignment: .leading)
        .accessibilityHidden(true)
    }

    private var preamp: some View {
        VStack(spacing: 10) {
            let layout =
                dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
            layout {
                SettingsRowText(text: String(localized: "Preamp", comment: "Equalizer preamplifier gain."))
                if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 8) }
                SettingsRowText(text: SettingsFormatting.decibels(equalizer.preamp))
                    .foregroundStyle(.secondaryText)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Slider(value: preampBinding, in: EqualizerSettings.gainRange, step: 0.5) { editing in
                onEditingChanged(editing)
            }
            .tint(SongbirdColor.accent)
            .frame(minHeight: 44)
            .accessibilityLabel("Preamp")
            .accessibilityValue(SettingsFormatting.accessibleDecibels(equalizer.preamp))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .settingsSurface()
    }

    private func bandBinding(_ index: Int) -> Binding<Float> {
        Binding {
            equalizer.bands.indices.contains(index) ? equalizer.bands[index] : 0
        } set: { gain in
            var value = equalizer
            if value.bands.count != EqualizerSettings.frequencies.count {
                value.bands = EqualizerSettings.frequencies.indices.map {
                    equalizer.bands.indices.contains($0) ? equalizer.bands[$0] : 0
                }
            }
            value.bands[index] = gain
            value.preset = .custom
            equalizer = value
        }
    }

    private var preampBinding: Binding<Float> {
        Binding {
            equalizer.preamp
        } set: { gain in
            var value = equalizer
            value.preamp = gain
            value.preset = .custom
            equalizer = value
        }
    }
}

private struct EqualizerBandSlider: View {
    @Binding var value: Float
    let frequency: Float
    let onEditingChanged: (Bool) -> Void
    /// The gain a drag started from, while one is under way.
    @State private var dragStart: Float?
    @State private var zeroCrossings = 0

    var body: some View {
        GeometryReader { geometry in
            let travel = max(1, geometry.size.height - 22)
            let fraction = CGFloat((EqualizerSettings.gainRange.upperBound - value) / 24)
            ZStack(alignment: .top) {
                Capsule()
                    .fill(.white.opacity(0.14))
                    .overlay(alignment: .bottom) {
                        Capsule()
                            .fill(SongbirdColor.accent)
                            .frame(height: geometry.size.height - travel * fraction - 11)
                    }
                    .frame(width: 4, height: geometry.size.height)
                Circle()
                    .fill(.white)
                    .overlay { Circle().strokeBorder(SongbirdColor.accent, lineWidth: 3) }
                    .frame(width: 22, height: 22)
                    .offset(y: travel * fraction)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
            // Only the knob is dragged. The sliders fill most of the page, and a finger put on them to scroll it
            // moved that band to the finger's height and wrote over the listener's own curve.
            .onTapGesture { place in
                onEditingChanged(true)
                setGain(at: place.y, travel: travel)
                onEditingChanged(false)
            }
            .overlay(alignment: .top) {
                Color.clear
                    .frame(height: Self.knobReach)
                    .contentShape(.rect)
                    .offset(y: travel * fraction + 11 - Self.knobReach / 2)
                    .gesture(
                        // Measured on the screen: the knob, and this with it, moves under the finger.
                        DragGesture(minimumDistance: 0, coordinateSpace: .global)
                            .onChanged { drag in
                                // A drag the system cut short never ended: the next one starts from where it is.
                                if dragStart == nil || drag.translation == .zero {
                                    dragStart = value
                                    onEditingChanged(true)
                                }
                                setGain(from: dragStart ?? value, moved: drag.translation.height, travel: travel)
                            }
                            .onEnded { drag in
                                setGain(from: dragStart ?? value, moved: drag.translation.height, travel: travel)
                                dragStart = nil
                                onEditingChanged(false)
                            }
                    )
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(Int(frequency).formatted(.number.grouping(.never))) hertz")
        .accessibilityValue(SettingsFormatting.accessibleDecibels(value))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: updateGain(min(EqualizerSettings.gainRange.upperBound, value + 0.5))
            case .decrement: updateGain(max(EqualizerSettings.gainRange.lowerBound, value - 0.5))
            @unknown default: return
            }
            onEditingChanged(false)
        }
        .sensoryFeedback(.selection, trigger: zeroCrossings)
    }

    /// How much of the band's height around the knob takes hold of it.
    private static let knobReach: CGFloat = 56

    private func setGain(from start: Float, moved distance: CGFloat, travel: CGFloat) {
        let gain = start - Float(distance / travel) * 24
        let range = EqualizerSettings.gainRange
        updateGain((min(range.upperBound, max(range.lowerBound, gain)) * 2).rounded() / 2)
    }

    private func setGain(at y: CGFloat, travel: CGFloat) {
        let fraction = Float(min(1, max(0, (y - 11) / travel)))
        let gain = EqualizerSettings.gainRange.upperBound - fraction * 24
        updateGain((gain * 2).rounded() / 2)
    }

    private func updateGain(_ gain: Float) {
        if value != 0 && (gain == 0 || value * gain < 0) {
            zeroCrossings += 1
        }
        value = gain
    }
}

private struct PresetChipLayout: Layout {
    let rowSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrangement(width: bounds.width, subviews: subviews).frames
        for (index, frame) in frames.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func arrangement(width: CGFloat?, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let availableWidth = width ?? .greatestFiniteMagnitude
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        for subview in subviews {
            let ideal = subview.sizeThatFits(.unspecified)
            let size = subview.sizeThatFits(ProposedViewSize(width: min(ideal.width, availableWidth), height: nil))
            if x > 0 && x + size.width > availableWidth {
                x = 0
                y += rowHeight + rowSpacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + 8
            rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: width ?? usedWidth, height: y + rowHeight), frames)
    }
}

#if DEBUG
/// `fixture-equalizer`: the page without an account, its bands kept only while it is open.
struct EqualizerFixtureScreen: View {
    @State private var equalizer = EqualizerSettings.preset(.lateNight)
    @State private var isEnabled = true

    var body: some View {
        NavigationStack {
            EqualizerContent(
                equalizer: $equalizer, isEnabled: $isEnabled,
                selectPreset: { equalizer = .preset($0) }, onEditingChanged: { _ in }
            )
        }
    }
}
#endif

#Preview {
    NavigationStack {
        EqualizerContent(
            equalizer: .constant(.preset(.lateNight)),
            isEnabled: .constant(true),
            selectPreset: { _ in },
            onEditingChanged: { _ in }
        )
    }
}

#Preview("Equalizer · Accessibility") {
    NavigationStack {
        EqualizerContent(
            equalizer: .constant(.preset(.lateNight)),
            isEnabled: .constant(true),
            selectPreset: { _ in },
            onEditingChanged: { _ in }
        )
    }
    .dynamicTypeSize(.accessibility5)
    .preferredColorScheme(.dark)
}
