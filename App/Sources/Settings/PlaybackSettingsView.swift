import Ambience
import DesignSystem
import LyricsKit
import PlaybackEngine
import Player
import ServerKit
import SwiftUI

/// The playback settings pages. They were one page, "Quality & transitions", holding six unrelated groups; Settings
/// now links to each from the group it belongs to.
enum PlaybackSettingsPage: Hashable, Sendable {
    /// Streaming quality and, with allstarr, original files.
    case quality
    case loudness
    /// Gapless playback and crossfade.
    case betweenSongs
    /// The mini player's two rows.
    case miniPlayer
    /// Test builds only: lyric timing and the beat's lead. It sat under Mini player, where it had no business.
    case testTuning

    var title: String {
        switch self {
        case .quality: String(localized: "Streaming quality")
        case .loudness: String(localized: "Loudness")
        case .betweenSongs: String(localized: "Crossfade")
        case .miniPlayer: String(localized: "Mini player")
        case .testTuning: String(localized: "Test tuning")
        }
    }
}

struct PlaybackSettingsView: View {
    var page = PlaybackSettingsPage.quality
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @State private var crossfadeSeconds: Double = 0
    @State private var isEditingCrossfade = false
    @State private var lastNormalization: PlaybackSettings.Normalization = .track
    @State private var updates = SettingsUpdateDebouncer()

    var body: some View {
        PlaybackSettingsContent(
            isAllstarrConnected: accounts.currentCapabilities != nil || accounts.currentAccount?.isAllstarr == true,
            quality: Binding(
                get: { player.qualitySettings },
                set: { player.update(quality: $0) }
            ),
            crossfadeIsOn: Binding(
                get: { crossfadeSeconds > 0 },
                set: { enabled in
                    updates.flush()
                    isEditingCrossfade = false
                    player.update(crossfadeEnabled: enabled)
                    crossfadeSeconds = player.playbackSettings.crossfadeSeconds
                }
            ),
            crossfadeSeconds: Binding(
                get: { crossfadeSeconds },
                set: {
                    crossfadeSeconds = $0
                    updates.schedule { applyCrossfade() }
                }
            ),
            dontCrossfadeInsideAlbums: Binding(
                get: { !player.playbackSettings.crossfadeInsideAlbums },
                set: { value in
                    var settings = player.playbackSettings
                    settings.crossfadeInsideAlbums = !value
                    player.update(playback: settings)
                }
            ),
            normalizationIsOn: Binding(
                get: { player.playbackSettings.normalization != .off },
                set: { value in
                    setNormalization(value ? lastNormalization : .off)
                }
            ),
            normalization: Binding(
                get: { player.playbackSettings.normalization },
                set: { setNormalization($0) }
            ),
            onCrossfadeEditingChanged: { editing in
                isEditingCrossfade = editing
                if !editing { updates.flush() }
            },
            supportsLyrics: accounts.musicFeatures.showsLyrics,
            page: page
        )
        .onAppear {
            crossfadeSeconds = player.playbackSettings.crossfadeSeconds
            rememberNormalization(player.playbackSettings.normalization)
        }
        .onChange(of: player.playbackSettings.crossfadeSeconds) { _, value in
            if !isEditingCrossfade && !updates.hasPendingUpdate {
                crossfadeSeconds = value
            }
        }
        .onChange(of: player.playbackSettings.normalization) { _, value in
            rememberNormalization(value)
        }
        .onChange(of: player.accountId) { _, _ in
            updates.cancel()
            isEditingCrossfade = false
            crossfadeSeconds = player.playbackSettings.crossfadeSeconds
            lastNormalization = .track
            rememberNormalization(player.playbackSettings.normalization)
        }
        .onDisappear { updates.flush() }
    }

    private func applyCrossfade() {
        var settings = player.playbackSettings
        guard settings.crossfadeSeconds != crossfadeSeconds else { return }
        settings.crossfadeSeconds = crossfadeSeconds
        player.update(playback: settings)
    }

    private func setNormalization(_ value: PlaybackSettings.Normalization) {
        rememberNormalization(value)
        var settings = player.playbackSettings
        settings.normalization = value
        player.update(playback: settings)
    }

    private func rememberNormalization(_ value: PlaybackSettings.Normalization) {
        if value != .off { lastNormalization = value }
    }
}

private struct PlaybackSettingsContent: View {
    let isAllstarrConnected: Bool
    @Binding var quality: StreamingQualitySettings
    @Binding var crossfadeIsOn: Bool
    @Binding var crossfadeSeconds: Double
    @Binding var dontCrossfadeInsideAlbums: Bool
    @Binding var normalizationIsOn: Bool
    @Binding var normalization: PlaybackSettings.Normalization
    let onCrossfadeEditingChanged: (Bool) -> Void
    var supportsLyrics = true
    var page = PlaybackSettingsPage.quality
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(MiniPlayerRows.topKey) private var miniPlayerTopRow: MiniPlayerRow = MiniPlayerRows.initial.top
    @AppStorage(MiniPlayerRows.bottomKey) private var miniPlayerBottomRow: MiniPlayerRow = MiniPlayerRows.initial.bottom

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                BrowseContentTitle(title: page.title)
                if page == .quality {
                    SettingsSection(
                        footer: String(localized: "Lower settings use less data.")
                    ) {
                        qualityMenu(String(localized: "On Wi-Fi"), selection: $quality.onWiFi)
                        SettingsDivider()
                        // A phone's hotspot counts as cellular, and is all the cellular most iPads ever have.
                        qualityMenu(
                            ThisDevice.isPad
                                ? String(localized: "On cellular or a hotspot") : String(localized: "On cellular"),
                            selection: $quality.onCellular
                        )
                    }
                    if isAllstarrConnected {
                        SettingsSection(
                            title: String(localized: "Play original files"),
                            footer: String(
                                localized:
                                    "Plays the streaming service's own file instead of a smaller copy."
                            )
                        ) {
                            SettingsSegmentedPicker(
                                title: String(localized: "Play original files"),
                                selection: $quality.originalFilePreference
                            ) {
                                Text("Always").tag(OriginalFilePreference.always)
                                Text("Wi-Fi only").tag(OriginalFilePreference.wiFiOnly)
                                Text("Never").tag(OriginalFilePreference.never)
                            }
                        }
                    }
                }
                if page == .betweenSongs {
                    SettingsSection {
                        SettingsValueRow(
                            title: String(localized: "Gapless playback"), value: String(localized: "Always on"))
                        SettingsDivider()
                        Toggle(isOn: $crossfadeIsOn) {
                            SettingsRowText(text: String(localized: "Crossfade"))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .frame(minHeight: 46)
                        .accessibilityLabel("Crossfade")
                        if crossfadeIsOn {
                            VStack(spacing: 0) {
                                SettingsDivider()
                                crossfade
                                SettingsDivider()
                                Toggle(isOn: $dontCrossfadeInsideAlbums) {
                                    VStack(alignment: .leading, spacing: 0) {
                                        SettingsRowText(text: String(localized: "Don't crossfade inside albums"))
                                        Text("Keeps live and continuous albums seamless")
                                            .font(.footnote)
                                            .foregroundStyle(.secondaryText)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .frame(minHeight: 46)
                                .accessibilityLabel("Don't crossfade inside albums")
                                .accessibilityHint("Keeps live and continuous albums seamless")
                            }
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                    .animation(reduceMotion ? nil : SongbirdMotion.quick, value: crossfadeIsOn)
                }
                if page == .loudness {
                    SettingsSection {
                        Toggle(isOn: $normalizationIsOn) {
                            SettingsRowText(text: String(localized: "Volume normalization"))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .frame(minHeight: 46)
                        .accessibilityLabel("Volume normalization")
                        if normalizationIsOn {
                            SettingsDivider()
                            SettingsSegmentedPicker(title: String(localized: "Normalize by"), selection: $normalization)
                            {
                                Text("By song").tag(PlaybackSettings.Normalization.track)
                                Text("By album").tag(PlaybackSettings.Normalization.album)
                            }
                        }
                    }
                }
                if page == .miniPlayer {
                    SettingsSection(
                        footer: supportsLyrics && miniPlayerRows.needsLyrics
                            ? String(
                                localized:
                                    "Without timed lyrics, the rows show title and artist."
                            )
                            : nil
                    ) {
                        miniPlayerRowMenu(.top)
                        SettingsDivider()
                        miniPlayerRowMenu(.bottom)
                    }
                }
                #if DEBUG
                if page == .testTuning {
                    if supportsLyrics { LyricsTimingTuning() }
                    BeatTimingTuning()
                    QueueSnapTuning()
                    StallLogSection()
                }
                #endif
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
            .padReadingWidth()
        }
        .phoneLandscapeReadingWidth()
        .settingsTheme()
        .navigationTitle(page.title)
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
    }

    private var crossfade: some View {
        VStack(spacing: 12) {
            let layout =
                dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
            layout {
                SettingsRowText(text: String(localized: "Length"))
                if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 8) }
                SettingsRowText(text: SettingsFormatting.crossfade(crossfadeSeconds))
                    .foregroundStyle(.secondaryText)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 2) {
                Slider(value: crossfadeLength, in: 1...12, step: 1) { editing in
                    onCrossfadeEditingChanged(editing)
                }
                .frame(minHeight: 44)
                .accessibilityLabel("Crossfade length")
                .accessibilityValue(SettingsFormatting.crossfade(crossfadeSeconds))
                HStack {
                    Text("1 s")
                    Spacer()
                    Text("12 s")
                }
                .font(.caption)
                .foregroundStyle(.secondaryText)
                .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var crossfadeLength: Binding<Double> {
        Binding(
            // The slider remains in range while its removal animates after switching off.
            get: { max(1, crossfadeSeconds) },
            set: { if crossfadeIsOn { crossfadeSeconds = $0 } }
        )
    }

    private func qualityMenu(_ title: String, selection: Binding<StreamingQuality>) -> some View {
        SettingsRowMenu {
            Picker(title, selection: selection) {
                ForEach(StreamingQuality.allCases, id: \.self) { quality in
                    Text(SettingsFormatting.qualityDescription(quality)).tag(quality)
                }
            }
        } label: {
            QualityMenuLabel(title: title, quality: selection.wrappedValue)
        }
        .accessibilityLabel(title)
        .accessibilityValue(SettingsFormatting.qualityDescription(selection.wrappedValue))
    }

    private var miniPlayerRows: MiniPlayerRows {
        supportsLyrics ? MiniPlayerRows(top: miniPlayerTopRow, bottom: miniPlayerBottomRow).resolved : .standard
    }

    /// Saves both rows, since choosing one can change the other.
    private func miniPlayerRow(_ position: MiniPlayerRows.Position) -> Binding<MiniPlayerRow> {
        Binding(
            get: { miniPlayerRows[position] },
            set: { row in
                let rows = miniPlayerRows.choosing(row, for: position)
                miniPlayerTopRow = rows.top
                miniPlayerBottomRow = rows.bottom
            }
        )
    }

    private func miniPlayerRowMenu(_ position: MiniPlayerRows.Position) -> some View {
        let title = position == .top ? String(localized: "Top row") : String(localized: "Bottom row")
        let accessibilityTitle =
            position == .top
            ? String(localized: "Mini player top row")
            : String(localized: "Mini player bottom row")
        let selection = miniPlayerRows[position]
        return SettingsRowMenu {
            Picker(accessibilityTitle, selection: miniPlayerRow(position)) {
                ForEach(miniPlayerRows.choices(for: position).filter { supportsLyrics || !$0.isLyric }, id: \.self) {
                    row in
                    Text(row.name).tag(row)
                }
            }
        } label: {
            let layout =
                dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 12))
            layout {
                SettingsRowText(text: title)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 4) {
                    Text(selection.name)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.white.dimmed(0.35))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(.secondaryText)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(minHeight: 46)
            .contentShape(.rect)
        }
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(selection.name)
    }
}

private struct QualityMenuLabel: View {
    let title: String
    let quality: StreamingQuality
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            SettingsRowText(text: title)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 4) {
                Text(SettingsFormatting.qualityDescription(quality))
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.white.dimmed(0.35))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.secondaryText)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minHeight: 46)
        .contentShape(.rect)
    }
}

#if DEBUG
/// Test builds only: how near a section label the queue must be going to stop for the label to take it
/// (`QueueSnap`), to find by feel.
private struct QueueSnapTuning: View {
    @AppStorage(QueueSnap.reachKey) private var reach = QueueSnap.standardReach

    var body: some View {
        SettingsSection(
            title: "Queue snap",
            footer:
                "Test builds only. Let go within this many songs of a section label in the queue and the list comes to rest on the label."
        ) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    SettingsRowText(text: "Reach")
                    Spacer(minLength: 8)
                    Text(reach == 1 ? "1 song" : "\(reach.formatted(.number.precision(.fractionLength(0...2)))) songs")
                        .monospacedDigit()
                        .foregroundStyle(.secondaryText)
                }
                Slider(value: $reach, in: 0.5...3, step: 0.25)
                    .accessibilityLabel("Queue snap reach")
                    .accessibilityValue("\(reach.formatted(.number.precision(.fractionLength(0...2)))) songs")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }
}

/// Test builds only: lets the Now Playing colors go back to following the beat after it has played, to compare by ear
/// with the standard way (measured before it plays), and sets how early a hit shows.
private struct BeatTimingTuning: View {
    @AppStorage(NowPlayingBeatLevels.aheadKey) private var measuresAhead = true
    @AppStorage(NowPlayingBeatLevels.leadKey) private var lead = NowPlayingBeatLevels.standardLead
    @AppStorage(NowPlayingBeatLevels.colorsKey) private var colors = AmbientBeatColors.standard.rawValue

    var body: some View {
        SettingsSection(
            title: "Colors and the beat",
            footer:
                "Test builds only. Colors on the beat: Clouds take turns swells one part of the cover more on each hit and hands the lead on every fourth; Loud parts richer deepens the colors in loud passages and softens them in quiet ones; Both does the two; Hits tint gives each hit a moment of the cover’s boldest color; Size and light only is how it was. Beat from queued audio, on: the colors read the beat from audio before it plays, so a hit can show as you hear it. Off: they hear it after it has played, about a tenth of a second late on the \(ThisDevice.name)’s speaker. Lead: slide right if the colors still feel late, left if they jump early. A change takes a few seconds to show."
        ) {
            HStack(spacing: 12) {
                // A menu picker outside a form hides its label, which left the choice standing without a name.
                if ThisDevice.isPad {
                    SettingsRowText(text: "Colors on the beat")
                    Spacer(minLength: 0)
                }
                Picker(selection: $colors) {
                    ForEach(AmbientBeatColors.allCases, id: \.self) { way in
                        Text(Self.name(of: way)).tag(way.rawValue)
                    }
                } label: {
                    SettingsRowText(text: "Colors on the beat")
                }
                .pickerStyle(.menu)
                .accessibilityLabel("Colors on the beat")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(minHeight: 46)
            SettingsDivider()
            Toggle(isOn: $measuresAhead) {
                SettingsRowText(text: "Beat from queued audio")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(minHeight: 46)
            .accessibilityLabel("Beat from queued audio")
            if measuresAhead {
                SettingsDivider()
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        SettingsRowText(text: "Lead")
                        Spacer(minLength: 8)
                        Text("\(Int(lead)) ms")
                            .monospacedDigit()
                            .foregroundStyle(.secondaryText)
                    }
                    Slider(value: $lead, in: 0...160, step: 10)
                        .accessibilityLabel("Lead")
                        .accessibilityValue("\(Int(lead)) milliseconds")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .onChange(of: measuresAhead, initial: true) { NowPlayingBeatLevels.measuresAhead = measuresAhead }
        .onChange(of: lead, initial: true) { NowPlayingBeatLevels.lead = lead / 1_000 }
        .onChange(of: colors, initial: true) {
            AmbientBeatColors.current = AmbientBeatColors(rawValue: colors) ?? .standard
        }
    }

    private static func name(of way: AmbientBeatColors) -> String {
        switch way {
        case .still: "Size and light only"
        case .turns: "Clouds take turns"
        case .richer: "Loud parts richer"
        case .turnsAndRicher: "Both"
        case .flash: "Hits tint"
        }
    }
}

/// Test builds only: shifts lyrics earlier or later and shapes the sweep, so the right values can be found
/// by feel, then built in.
private struct LyricsTimingTuning: View {
    @AppStorage(LyricsFrameTime.tuningKey) private var milliseconds: Double = 0
    @AppStorage(LyricsSweepTuning.edgeKey) private var edge = LyricsStyle.softSweepEdge
    @AppStorage(LyricsSweepTuning.smoothingKey) private var smoothing = LyricsStyle.softSweepSmoothing * 1000

    var body: some View {
        SettingsSection(
            title: "Lyrics timing",
            footer:
                "Test builds only. Timing: slide right if lyrics feel late, left if they feel early. Softness changes the highlight’s edge. Smoothing softens abrupt word timing; set it to zero for exact source timing."
        ) {
            VStack(alignment: .leading, spacing: 12) {
                slider("Lyrics timing", value: $milliseconds, in: -150...300, step: 10, label: label)
                slider(
                    "Sweep softness", value: $edge, in: 0.4...2.4, step: 0.1,
                    label: edge.formatted(.number.precision(.fractionLength(1))) + " em")
                slider("Sweep smoothing", value: $smoothing, in: 0...240, step: 20, label: "\(Int(smoothing)) ms")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .onChange(of: milliseconds, initial: true) { LyricsFrameTime.tuning = milliseconds / 1000 }
        .onChange(of: edge, initial: true) { LyricsSweepTuning.edge = edge }
        .onChange(of: smoothing, initial: true) { LyricsSweepTuning.smoothing = smoothing / 1000 }
    }

    private func slider(
        _ title: String, value: Binding<Double>, in range: ClosedRange<Double>, step: Double, label: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                SettingsRowText(text: title)
                Spacer(minLength: 8)
                Text(label)
                    .monospacedDigit()
                    .foregroundStyle(.secondaryText)
            }
            Slider(value: value, in: range, step: step)
                .accessibilityLabel(title)
                .accessibilityValue(label)
        }
    }

    private var label: String {
        let value = Int(milliseconds.rounded())
        if value == 0 { return "0 ms" }
        return value > 0 ? "\(value) ms earlier" : "\(-value) ms later"
    }
}
#endif

#Preview {
    NavigationStack {
        PlaybackSettingsContent(
            isAllstarrConnected: true,
            quality: .constant(StreamingQualitySettings()),
            crossfadeIsOn: .constant(true),
            crossfadeSeconds: .constant(6),
            dontCrossfadeInsideAlbums: .constant(true),
            normalizationIsOn: .constant(true),
            normalization: .constant(.track),
            onCrossfadeEditingChanged: { _ in }
        )
    }
}

#Preview("Playback · Jellyfin") {
    NavigationStack {
        PlaybackSettingsContent(
            isAllstarrConnected: false,
            quality: .constant(StreamingQualitySettings()),
            crossfadeIsOn: .constant(false),
            crossfadeSeconds: .constant(0),
            dontCrossfadeInsideAlbums: .constant(true),
            normalizationIsOn: .constant(true),
            normalization: .constant(.track),
            onCrossfadeEditingChanged: { _ in }
        )
    }
}
