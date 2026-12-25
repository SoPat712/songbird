import DesignSystem
import Player
import SwiftUI
import UIKit

/// Sleep timer presets, the active countdown and cancellation.
struct SleepTimerView: View {
    let palette: ArtworkPalette?
    var isPopover = false
    @Environment(PlayerController.self) private var player
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape

    var body: some View {
        if isPopover {
            content
                .frame(width: 360)
                .presentationSizing(.fitted)
                .presentationCompactAdaptation(.popover)
                .presentationCornerRadius(24)
                .presentationBackground(Color(.systemBackground))
        } else {
            content
                .sheetShape(
                    phone: dynamicTypeSize.isAccessibilitySize || isPhoneLandscape
                        ? [.large] : [.height(510), .large],
                    cornerRadius: 36, pad: .fitted(about: 400), padCornerRadius: 36
                )
                .presentationBackground {
                    let background = palette?.background ?? Color(.systemBackground)
                    Color.clear
                        .glassEffect(
                            .regular.tint(background.opacity(0.78)), in: .rect(cornerRadius: SongbirdRadius.sheet)
                        )
                        .background(background.opacity(0.8))
                }
        }
    }

    private var content: some View {
        SleepTimerContent(
            timer: player.sleepTimer,
            color: isPopover ? .primary : palette?.primaryText ?? .primary,
            background: isPopover ? Color(.systemBackground) : palette?.background ?? Color(.systemBackground),
            canEndAlbum: player.currentTrack?.albumId != nil || player.currentTrack?.album != nil,
            supportsFade: player.supportsSleepTimerFade,
            onMinutes: player.startSleepTimer,
            onEndOfTrack: player.startSleepTimerAtEndOfTrack,
            onEndOfAlbum: player.startSleepTimerAtEndOfAlbum,
            onCancel: player.cancelSleepTimer,
            fadeEnabled: Binding(
                get: { player.sleepTimerFadeEnabled },
                set: { player.update(sleepTimerFadeEnabled: $0) }
            ),
            isPopover: isPopover,
            // A sheet to pick from has the one ✕ at its top right; the popover on a tablet closes by a tap outside.
            close: isPopover ? nil : { dismiss() }
        )
    }
}

struct SleepTimerContent: View {
    let timer: SleepTimer?
    let color: Color
    let background: Color
    let canEndAlbum: Bool
    let supportsFade: Bool
    let onMinutes: @MainActor (Int) -> Void
    let onEndOfTrack: @MainActor () -> Void
    let onEndOfAlbum: @MainActor () -> Void
    let onCancel: @MainActor () -> Void
    var fadeEnabled: Binding<Bool> = .constant(true)
    var isPopover = false
    /// Closes the sheet; nil in the popover, which keeps its moon.
    var close: (@MainActor () -> Void)? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var popoverHeight: CGFloat = 239
    @ScaledMetric(relativeTo: .largeTitle) private var countdownSize: CGFloat = 40
    @ScaledMetric(relativeTo: .body) private var fadeLabelSize: CGFloat = 16
    @ScaledMetric(relativeTo: .subheadline) private var endLabelSize: CGFloat = 14
    @ScaledMetric(relativeTo: .title2) private var popoverMoonSize: CGFloat = 22
    @State private var showsCustom = false
    /// The last length chosen under Custom, offered first the next time.
    @AppStorage("sleepTimer.customMinutes") private var customMinutes = 90

    var body: some View {
        if isPopover {
            ScrollView {
                content
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.height
                    } action: {
                        popoverHeight = $0
                    }
            }
            .frame(idealHeight: popoverHeight)
            .foregroundStyle(color)
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
        } else {
            ScrollView { content.phoneLandscapeReadingWidth() }
                .foregroundStyle(color)
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(ThisDevice.isPad ? .basedOnSize : .automatic)
                .reportsSheetHeight()
        }
    }

    private var content: some View {
        VStack(spacing: isPopover ? 14 : 16) {
            HStack(spacing: isPopover ? 10 : 12) {
                Text("Sleep timer")
                    .font(isPopover ? .title3.weight(.heavy) : .title2.weight(.heavy))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                if let close {
                    SheetCloseButton(close: close)
                        .foregroundStyle(color)
                        // The 44-point button doesn't make the title's row taller than its words.
                        .padding(.vertical, -8)
                } else {
                    Image(systemName: "moon")
                        .font(.system(size: isPopover ? popoverMoonSize : 24))
                        .foregroundStyle(isPopover ? SongbirdColor.accent : color.opacity(0.8))
                        .accessibilityHidden(true)
                }
            }
            if !isPopover {
                countdown
            }
            presets
            Toggle(isOn: fadeEnabled) {
                Text("Fade out in the last minute")
                    .font(isPopover ? .subheadline : .system(size: fadeLabelSize))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .tint(SongbirdColor.accent)
            .padding(.horizontal, 14)
            .padding(.vertical, isPopover ? 7 : 8)
            .frame(minHeight: 46)
            .background(
                isPopover ? SongbirdColor.accentTint : color.opacity(0.08), in: .rect(cornerRadius: SongbirdRadius.card)
            )
            .disabled(!supportsFade)
            .accessibilityLabel("Fade out in the last minute")
            .accessibilityHint(
                supportsFade ? "" : String(localized: "Volume fading is unavailable. Music pauses when the timer ends.")
            )
            if isPopover, timer != nil {
                cancelButton
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, isPopover ? 18 : 28)
        .padding(.bottom, isPopover ? 18 : 20)
    }

    private var countdown: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let layout =
                dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                : AnyLayout(HStackLayout(spacing: 12))
            layout {
                VStack(alignment: .leading, spacing: 0) {
                    if let countdownTitle {
                        Text(countdownTitle)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(color.dimmed(0.7))
                    }
                    Text(countdownText(at: timeline.date))
                        .font(
                            timer?.remaining(at: timeline.date) == nil
                                ? .title2.weight(.heavy) : .system(size: countdownSize, weight: .heavy)
                        )
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
                // As tall as with a timer set, so the lengths under it stay put when one is picked.
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                if timer != nil {
                    cancelButton
                }
            }
            .padding(16)
            .background(color.opacity(0.1), in: .rect(cornerRadius: SongbirdRadius.card))
            .accessibilityElement(children: .contain)
        }
    }

    private var cancelButton: some View {
        Button(action: onCancel) {
            Text("Turn Off")
                .font(.subheadline.bold())
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
        }
        .buttonStyle(.glassProminent)
        .tint(isPopover ? SongbirdColor.accent : color)
        .foregroundStyle(isPopover ? SongbirdColor.onAccent : background)
        .accessibilityLabel("Turn off sleep timer")
    }

    private var presets: some View {
        VStack(spacing: 8) {
            presetGrid
            custom
        }
    }

    /// Any length from a minute to almost a day, on a wheel like the Clock app's timer. The tile names the length
    /// once one is running, or the last one chosen.
    private var custom: some View {
        let running = timer?.minutes.flatMap { Self.presetMinutes.contains($0) ? nil : $0 }
        let length = SleepTimerLength.text(minutes: running ?? customMinutes)
        return preset(
            running == nil
                ? String(
                    localized: "Custom · \(length)",
                    comment: "Sleep timer tile that opens a wheel to pick any length; names the last length chosen.")
                : String(localized: "\(length) (custom)", comment: "Sleep timer tile while a custom length runs."),
            selected: running != nil, smaller: false
        ) {
            showsCustom = true
        }
        .accessibilityLabel("Custom length")
        .accessibilityValue(running.map { _ in String(localized: "\(length), running") } ?? length)
        .accessibilityHint("Opens a wheel to pick any length")
        .popover(isPresented: $showsCustom, arrowEdge: .bottom) {
            SleepTimerCustomPicker(minutes: customMinutes) { minutes in
                customMinutes = minutes
                showsCustom = false
                onMinutes(minutes)
            }
            .presentationCompactAdaptation(.popover)
            // The tiles under it shouldn't show through the wheel's numbers.
            .presentationBackground(.thickMaterial)
        }
    }

    private static let presetMinutes = [15, 30, 45, 60]

    private var presetGrid: some View {
        LazyVGrid(
            columns: Array(
                repeating: GridItem(.flexible(), spacing: 8), count: dynamicTypeSize.isAccessibilitySize ? 1 : 3),
            spacing: 8
        ) {
            ForEach(Self.presetMinutes, id: \.self) { minutes in
                preset(
                    minutes == 60
                        ? String(localized: "1 hour")
                        : String(
                            localized: "\(minutes.formatted(.number.grouping(.never))) min",
                            comment: "Sleep timer preset in minutes."), selected: timer?.minutes == minutes,
                    smaller: false
                ) {
                    onMinutes(minutes)
                }
                .accessibilityLabel(Text("Stop music in ^[\(minutes) minute](inflect: true)"))
            }
            preset(
                String(localized: "End of song"), selected: timer?.end == .endOfTrack, smaller: true,
                action: onEndOfTrack
            )
            .accessibilityLabel("Stop music at the end of this song")
            preset(
                String(localized: "End of album"), selected: timer?.end == .endOfAlbum, smaller: true,
                action: onEndOfAlbum
            )
            .disabled(!canEndAlbum)
            .accessibilityLabel("Stop music at the end of this album")
        }
    }

    private func preset(
        _ title: String, selected: Bool, smaller: Bool, action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            if isPopover {
                Text(title)
                    .font(.subheadline.weight(selected ? .bold : .semibold))
                    .foregroundStyle(SongbirdColor.accent)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(
                        selected ? SongbirdColor.accent.opacity(0.18) : SongbirdColor.accentTint,
                        in: .rect(cornerRadius: SongbirdRadius.control))
            } else {
                Text(title)
                    .font(
                        smaller
                            ? .system(size: endLabelSize, weight: selected ? .bold : .semibold)
                            : .subheadline.weight(selected ? .bold : .semibold)
                    )
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .glassEffect(
                        .regular.tint(color.opacity(selected ? 0.18 : 0.1)).interactive(),
                        in: .rect(cornerRadius: SongbirdRadius.card)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: SongbirdRadius.card)
                            .strokeBorder(color.opacity(selected ? 1 : 0.14), lineWidth: selected ? 2 : 1)
                    }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Reads on into the line under it: "Music stops in 14:59", "Music stops at End of song".
    /// Nil with no timer set: the sheet's own title already says what is off.
    private var countdownTitle: String? {
        switch timer?.end {
        case nil: nil
        case .date: String(localized: "Music stops in")
        case .endOfTrack, .endOfAlbum: String(localized: "Music stops at")
        }
    }

    private func countdownText(at date: Date) -> String {
        guard let timer else { return String(localized: "Off") }
        switch timer.end {
        case .date: return NowPlayingTime.string((timer.remaining(at: date) ?? 0).rounded(.up))
        case .endOfTrack: return String(localized: "End of song")
        case .endOfAlbum: return String(localized: "End of album")
        }
    }
}

/// How a sleep timer's length reads: "1 hr 20 min", "45 min".
enum SleepTimerLength {
    static func text(minutes: Int) -> String {
        let hours = minutes / 60
        let rest = minutes % 60
        switch (hours, rest) {
        case (0, _): return String(localized: "\(rest) min", comment: "Sleep timer length under an hour.")
        case (_, 0): return String(localized: "\(hours) hr", comment: "Sleep timer length in whole hours.")
        default:
            return String(localized: "\(hours) hr \(rest) min", comment: "Sleep timer length in hours and minutes.")
        }
    }
}

/// The wheel for a custom sleep timer and its Start button.
private struct SleepTimerCustomPicker: View {
    @State var minutes: Int
    let start: @MainActor (Int) -> Void

    var body: some View {
        VStack(spacing: 12) {
            CountdownWheel(minutes: $minutes)
                .frame(width: 280, height: 190)
            Button {
                start(minutes)
            } label: {
                Text("Start · \(SleepTimerLength.text(minutes: minutes))")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.glassProminent)
            .tint(SongbirdColor.accent)
            .foregroundStyle(SongbirdColor.onAccent)
            .accessibilityLabel(Text("Stop music in \(SleepTimerLength.text(minutes: minutes))"))
        }
        .padding(16)
        .frame(width: 312)
    }
}

/// UIKit's countdown wheel (hours and minutes, one minute to 23 hours 59), which SwiftUI has no picker for.
private struct CountdownWheel: UIViewRepresentable {
    @Binding var minutes: Int

    func makeUIView(context: Context) -> UIDatePicker {
        let picker = UIDatePicker()
        picker.datePickerMode = .countDownTimer
        picker.preferredDatePickerStyle = .wheels
        picker.minuteInterval = 1
        picker.countDownDuration = TimeInterval(max(1, minutes) * 60)
        picker.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        return picker
    }

    func updateUIView(_ picker: UIDatePicker, context: Context) {
        context.coordinator.minutes = $minutes
        let seconds = TimeInterval(max(1, minutes) * 60)
        if abs(picker.countDownDuration - seconds) >= 60 { picker.countDownDuration = seconds }
    }

    func makeCoordinator() -> Coordinator { Coordinator(minutes: $minutes) }

    @MainActor
    final class Coordinator: NSObject {
        var minutes: Binding<Int>

        init(minutes: Binding<Int>) { self.minutes = minutes }

        @objc func changed(_ picker: UIDatePicker) {
            // The wheel can't go below a minute; a zero it reports while settling is read as one.
            minutes.wrappedValue = max(1, Int((picker.countDownDuration / 60).rounded()))
        }
    }
}

private struct SleepTimerPopoverPreview: View {
    @State private var timer: SleepTimer?
    @State private var fadeEnabled = true

    init(timer: SleepTimer? = nil) {
        _timer = State(initialValue: timer)
    }

    var body: some View {
        SleepTimerContent(
            timer: timer, color: .primary, background: Color(.systemBackground),
            canEndAlbum: true, supportsFade: true,
            onMinutes: { timer = SleepTimer(end: .date(.now.addingTimeInterval(Double($0) * 60)), minutes: $0) },
            onEndOfTrack: { timer = SleepTimer(end: .endOfTrack) },
            onEndOfAlbum: { timer = SleepTimer(end: .endOfAlbum) },
            onCancel: { timer = nil }, fadeEnabled: $fadeEnabled, isPopover: true
        )
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(.systemBackground), in: .rect(cornerRadius: SongbirdRadius.cardLarge))
    }
}

#Preview("Sleep timer · iPad popover") {
    SleepTimerPopoverPreview()
}

#Preview("Sleep timer · iPad active popover") {
    SleepTimerPopoverPreview(timer: SleepTimer(end: .date(.now.addingTimeInterval(1_421)), minutes: 30))
}

#Preview("Sleep timer · iPad accessibility") {
    SleepTimerPopoverPreview(timer: SleepTimer(end: .endOfAlbum))
        .dynamicTypeSize(.accessibility5)
}
