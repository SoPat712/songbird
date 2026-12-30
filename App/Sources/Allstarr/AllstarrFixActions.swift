import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

enum AllstarrFixDestination: String, Identifiable {
    case playFrom, wrongSong, wrongLyrics, report

    var id: String { rawValue }

    var feature: AllstarrCapabilities.Feature {
        switch self {
        case .playFrom, .wrongSong: .fixesMatch
        case .wrongLyrics: .lyricsSources
        case .report: .reports
        }
    }

    var title: String {
        switch self {
        case .playFrom: String(localized: "Play From…", comment: "Song menu: choose which service the song plays from.")
        case .wrongSong:
            String(localized: "Wrong Song?", comment: "Action to choose a different recording of the current song.")
        case .wrongLyrics:
            String(localized: "Wrong Lyrics?", comment: "Action to choose another lyrics version for the current song.")
        case .report: String(localized: "Report", comment: "Action to report a problem with the current song.")
        }
    }
}

#if DEBUG
private struct DebugAllstarrFixDestinationKey: EnvironmentKey {
    static let defaultValue: AllstarrFixDestination? = nil
}

extension EnvironmentValues {
    var debugAllstarrFixDestination: AllstarrFixDestination? {
        get { self[DebugAllstarrFixDestinationKey.self] }
        set { self[DebugAllstarrFixDestinationKey.self] = newValue }
    }
}
#endif

struct AllstarrFixActions: View {
    enum Presentation {
        case tiles, linerNotes, songDetails
    }

    let track: PlayableTrack
    var presentation: Presentation = .tiles
    var color: Color = .primary
    var background: Color = Color(.systemBackground)
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @State private var destination: AllstarrFixDestination?
    #if DEBUG
    @Environment(\.debugAllstarrFixDestination) private var debugDestination
    #endif

    private var canRematch: Bool {
        AllstarrPresentation.canRematch(
            itemId: track.id, facts: factsStore?.facts(for: track.id),
            playback: factsStore?.playback(for: track.id)
        )
    }

    var body: some View {
        if let accounts {
            let candidates: [AllstarrFixDestination] =
                presentation == .songDetails
                ? [.wrongLyrics, .report] : [.wrongSong, .wrongLyrics, .report]
            // Each fix is chosen from what the server offers, so offline the sheets could only fail to load.
            let isOffline = OfflinePages.isOffline(accounts: accounts)
            let destinations = candidates.filter {
                !isOffline && ($0 != .wrongSong || canRematch)
                    && AllstarrPresentation.supports(
                        $0.feature, isAllstarr: accounts.currentConnection?.isAllstarr == true,
                        capabilities: accounts.currentCapabilities
                    )
            }
            AllstarrFixButtons(
                destinations: destinations, presentation: presentation, color: color, background: background
            ) {
                destination = $0
            }
            .sheet(item: $destination) { destination in
                AllstarrFixSheet(track: track, destination: destination)
            }
            .task(id: AllstarrFixFactsRequest(itemId: track.id, generation: factsStore?.generation)) {
                factsStore?.request([track.id])
            }
            #if DEBUG
            .task {
                // Song Details leaves these two to the song's menu; a debug run opens them from here all the same.
                guard let debugDestination,
                    [.wrongSong, .playFrom].contains(debugDestination) || destinations.contains(debugDestination)
                else { return }
                // Let Song Details finish presenting before opening its nested sheet.
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled, !UITestRouteSession.shared.isFinished, destination == nil else { return }
                destination = debugDestination
            }
            #endif
        }
    }
}

private struct AllstarrFixFactsRequest: Hashable {
    let itemId: String
    let generation: UUID?
}

private struct AllstarrFixButtons: View {
    let destinations: [AllstarrFixDestination]
    let presentation: AllstarrFixActions.Presentation
    let color: Color
    let background: Color
    let select: @MainActor (AllstarrFixDestination) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.self) private var environment
    @ScaledMetric(relativeTo: .title3) private var iconSize: CGFloat = 20
    @ScaledMetric(relativeTo: .subheadline) private var actionSize: CGFloat = 14

    private var isTile: Bool { presentation == .tiles }
    private var cornerRadius: CGFloat { isTile ? SongbirdRadius.card : SongbirdRadius.control }

    var body: some View {
        if presentation == .songDetails {
            songDetailsButtons
        } else if !destinations.isEmpty {
            let fill = buttonFill
            let layout =
                dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: isTile ? 8 : 6))
                : AnyLayout(HStackLayout(spacing: isTile ? 8 : 6))
            layout {
                ForEach(destinations) { destination in
                    Button {
                        select(destination)
                    } label: {
                        VStack(spacing: 5) {
                            if isTile {
                                icon(for: destination)
                                    .font(.system(size: iconSize))
                                    .frame(width: iconSize, height: iconSize)
                                    .accessibilityHidden(true)
                            }
                            Text(destination.title)
                                .font(isTile ? .caption.weight(.semibold) : .caption2.bold())
                                .multilineTextAlignment(.center)
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, isTile ? 10 : 8)
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: isTile ? 64 : 34)
                        .foregroundStyle(color)
                        .background(fill, in: .rect(cornerRadius: cornerRadius))
                        .overlay {
                            RoundedRectangle(cornerRadius: cornerRadius)
                                .strokeBorder(color.opacity(isTile ? 0.14 : 0.16), lineWidth: 1)
                        }
                        // The compact face retains a full-height touch target.
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        destination == .report ? String(localized: "Report a Problem") : destination.title)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var songDetailsButtons: some View {
        if !destinations.isEmpty {
            GlassEffectContainer(spacing: 8) {
                let layout =
                    dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: 8))
                    : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    ForEach(destinations) { destination in
                        let title = destination == .report ? String(localized: "Report a Problem") : destination.title
                        Button {
                            select(destination)
                        } label: {
                            Text(title)
                                .font(.system(size: actionSize, weight: .bold))
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .foregroundStyle(color)
                                .contentShape(.capsule)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .accessibilityLabel(title)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func icon(for destination: AllstarrFixDestination) -> some View {
        switch destination {
        case .playFrom:
            Image(systemName: "arrow.triangle.branch")
        case .wrongSong:
            Image(systemName: "arrow.left.arrow.right")
        case .wrongLyrics:
            Image(systemName: "text.badge.xmark")
        case .report:
            Image(systemName: "exclamationmark.bubble")
        }
    }

    private var buttonFill: Color {
        let text = color.resolve(in: environment)
        let base = background.resolve(in: environment)
        let foreground = [Double(text.red), Double(text.green), Double(text.blue)]
        let surface = zip([Double(base.red), Double(base.green), Double(base.blue)], foreground).map {
            $0.0 * 0.9 + $0.1 * 0.1
        }
        func luminance(_ components: [Double]) -> Double {
            let linear = components.map { value in
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return linear[0] * 0.2126 + linear[1] * 0.7152 + linear[2] * 0.0722
        }
        let textLuminance = luminance(foreground)
        func contrast(_ components: [Double]) -> Double {
            let fillLuminance = luminance(components)
            return (max(textLuminance, fillLuminance) + 0.05) / (min(textLuminance, fillLuminance) + 0.05)
        }
        // Composite the 10% fill against the palette so glass and shadows cannot lower contrast.
        guard contrast(surface) < 4.5 else {
            return Color(.sRGB, red: surface[0], green: surface[1], blue: surface[2])
        }

        // A palette can meet contrast before the translucent fill is added.
        let target = textLuminance > 0.5 ? 0.0 : 1.0
        func adjusted(_ amount: Double) -> [Double] {
            surface.map { $0 + (target - $0) * amount }
        }
        var lower = 0.0
        var upper = 1.0
        for _ in 0..<24 {
            let amount = (lower + upper) / 2
            if contrast(adjusted(amount)) >= 4.5 { upper = amount } else { lower = amount }
        }
        let fill = adjusted(upper)
        return Color(.sRGB, red: fill[0], green: fill[1], blue: fill[2])
    }
}

struct AllstarrFixSheet: View {
    let track: PlayableTrack
    let destination: AllstarrFixDestination
    @Environment(AccountManager.self) private var accounts
    @Environment(\.dismiss) private var dismiss
    @State private var openedSource: ItemFactsConnectionID?
    /// One service while the connection stays the same: a new one on every account refresh made the open sheet redraw
    /// its cards.
    @State private var openedService: AllstarrService?

    private var source: ItemFactsConnectionID {
        ItemFactsConnectionID(
            accountId: accounts.currentAccountId, connection: accounts.currentConnection,
            capabilities: accounts.currentCapabilities
        )
    }

    var body: some View {
        Group {
            if let service = openedService ?? currentService {
                let source = openedSource ?? source
                switch destination {
                case .playFrom:
                    PlayFromSheet(track: track, service: service, source: source)
                case .wrongSong:
                    WrongSongSheet(track: track, service: service, source: source)
                case .wrongLyrics:
                    WrongLyricsSheet(track: track, service: service, source: source)
                case .report:
                    ReportProblemSheet(track: track, service: service, source: source)
                }
            }
        }
        // A report is one short form; the versions to choose from can be many.
        .sheetShape(
            phone: [.large], cornerRadius: 22, pad: destination == .report ? .fitted(about: 600) : .form
        )
        .presentationBackground(Color(.systemGroupedBackground))
        // Dark for this sheet alone. `preferredColorScheme` reaches past the sheet to the window, so a light album
        // page behind it turned black while the sheet was up.
        .environment(\.colorScheme, .dark)
        .onAppear { if openedService == nil { followConnection() } }
        .onChange(of: source) { followConnection() }
        .onChange(of: accounts.currentConnection?.isAllstarr) { followConnection() }
    }

    /// Nil when the server can't take this fix.
    private var currentService: AllstarrService? {
        guard let connection = accounts.currentConnection,
            AllstarrPresentation.supports(
                destination.feature, isAllstarr: connection.isAllstarr, capabilities: accounts.currentCapabilities)
        else { return nil }
        return AllstarrService(connection: connection, capabilities: accounts.currentCapabilities)
    }

    /// Goes on over the account's present connection. Leaving home Wi-Fi moves the account to its other address, and
    /// that closed the sheet over a half-written report; only another account, or a server that can't take the fix,
    /// closes it.
    private func followConnection() {
        let source = source
        guard openedSource == nil || openedSource?.accountId == source.accountId, let service = currentService else {
            dismiss()
            return
        }
        guard openedSource != source || openedService == nil else { return }
        openedSource = source
        openedService = service
    }
}

@MainActor
func allstarrRequestIsCurrent(_ source: ItemFactsConnectionID, accounts: AccountManager) -> Bool {
    accounts.currentConnection?.isAllstarr == true
        && source
            == ItemFactsConnectionID(
                accountId: accounts.currentAccountId, connection: accounts.currentConnection,
                capabilities: accounts.currentCapabilities
            )
}

struct AllstarrPrimaryButtonStyle: ButtonStyle {
    var expands = true
    @Environment(\.allstarrSheetPalette) private var palette
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(palette.background)
            .padding(.horizontal, expands ? 0 : 8)
            .frame(maxWidth: expands ? .infinity : nil, minHeight: expands ? 50 : 44)
            .background(palette.primaryText, in: .capsule)
            .opacity(!isEnabled ? 0.4 : (configuration.isPressed ? 0.85 : 1))
    }
}

/// A save in progress and its result, in a button's place: a turning ring while the server answers, then a checkmark
/// that draws itself.
struct AllstarrSaveMark: View {
    let isSaving: Bool
    let isSaved: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isTurning = false
    @State private var isDrawn = false

    var body: some View {
        ZStack {
            Circle()
                .trim(from: 0, to: 0.7)
                .stroke(style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(isTurning ? 360 : 0))
                .opacity(isSaving ? 1 : 0)
                .animation(SongbirdMotion.quickOut, value: isSaving)
            AllstarrSaveCheckmark()
                .trim(from: 0, to: isDrawn ? 1 : 0)
                .stroke(style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 20, height: 20)
        .accessibilityHidden(true)
        .onChange(of: isSaving, initial: true) {
            if isSaving, !reduceMotion {
                withAnimation(.linear(duration: 0.8).repeatForever(autoreverses: false)) { isTurning = true }
            } else {
                isTurning = false
            }
        }
        .onChange(of: isSaved, initial: true) {
            if isSaved {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.35)) { isDrawn = true }
            } else {
                isDrawn = false
            }
        }
    }
}

private struct AllstarrSaveCheckmark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + rect.width * 0.14, y: rect.minY + rect.height * 0.55))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.40, y: rect.minY + rect.height * 0.80))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.88, y: rect.minY + rect.height * 0.22))
        return path
    }
}

/// A button's words on an allstarr sheet, which give way to the turning ring while its save is on the way and to the
/// checkmark once the server confirmed it. Every fix says it was saved this way, then its sheet closes.
struct AllstarrSavingLabel: View {
    let title: String
    let isSaving: Bool
    let isSaved: Bool

    var body: some View {
        ZStack {
            Text(title).opacity(isSaving || isSaved ? 0 : 1)
            AllstarrSaveMark(isSaving: isSaving && !isSaved, isSaved: isSaved)
        }
        .animation(SongbirdMotion.quickOut, value: isSaving)
    }
}

struct AllstarrFeedback: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

extension View {
    func allstarrFeedback(_ feedback: Binding<AllstarrFeedback?>) -> some View {
        alert(
            feedback.wrappedValue?.title ?? "",
            isPresented: Binding(
                get: { feedback.wrappedValue != nil },
                set: { if !$0 { feedback.wrappedValue = nil } }
            )
        ) {
            Button("OK", role: .cancel) { feedback.wrappedValue = nil }
        } message: {
            Text(feedback.wrappedValue?.message ?? "")
        }
    }
}

private struct AllstarrFixActionsPreview: View {
    let palette: ArtworkPalette
    var destinations: [AllstarrFixDestination] = [.wrongSong, .wrongLyrics, .report]

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                AllstarrFixButtons(
                    destinations: destinations, presentation: .tiles,
                    color: palette.primaryText, background: palette.background, select: { _ in }
                )
                AllstarrFixButtons(
                    destinations: destinations, presentation: .linerNotes,
                    color: palette.primaryText, background: palette.background, select: { _ in }
                )
            }
            .padding(18)
        }
        .frame(width: 320)
        .background(palette.background)
    }
}

#Preview("Fix actions · Dark artwork") {
    AllstarrFixActionsPreview(
        palette: ArtworkPalette(
            background: Color(red: 0.29, green: 0.06, blue: 0.14),
            primaryText: .white, secondaryText: .white.opacity(0.7), isDark: true
        )
    )
    .preferredColorScheme(.dark)
}

#Preview("Fix actions · Light artwork") {
    AllstarrFixActionsPreview(
        palette: ArtworkPalette(
            background: Color(red: 0.78, green: 0.88, blue: 0.74),
            primaryText: Color(white: 0.05), secondaryText: .black.opacity(0.6), isDark: false
        )
    )
    .preferredColorScheme(.light)
}

#Preview("Fix actions · Accessibility") {
    AllstarrFixActionsPreview(
        palette: ArtworkPalette(
            background: Color(red: 0.29, green: 0.06, blue: 0.14),
            primaryText: .white, secondaryText: .white.opacity(0.7), isDark: true
        )
    )
    .preferredColorScheme(.dark)
    .dynamicTypeSize(.accessibility5)
}

#Preview("Fix actions · Your library") {
    AllstarrFixActionsPreview(
        palette: ArtworkPalette(
            background: Color(red: 0.29, green: 0.06, blue: 0.14),
            primaryText: .white, secondaryText: .white.opacity(0.7), isDark: true
        ),
        destinations: [.wrongLyrics, .report]
    )
    .preferredColorScheme(.dark)
}

#Preview("Fix actions · Song Details") {
    AllstarrFixButtons(
        destinations: [.wrongLyrics, .report], presentation: .songDetails,
        color: .white, background: .black, select: { _ in }
    )
    .padding(18)
    .background {
        Color.clear
            .glassEffect(.regular, in: .rect(cornerRadius: SongbirdRadius.sheet))
            .background(.black.opacity(0.22), in: .rect(cornerRadius: SongbirdRadius.sheet))
    }
    .preferredColorScheme(.dark)
}
