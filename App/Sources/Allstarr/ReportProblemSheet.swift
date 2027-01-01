import DesignSystem
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI

struct ReportProblemSheet: View {
    let track: PlayableTrack
    let service: AllstarrService
    let source: ItemFactsConnectionID
    var playbackRequestId: String? = nil
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var kind: AllstarrReportKind
    @State private var details = ""
    @State private var isSending = false
    @State private var sent = false
    @State private var feedback: AllstarrFeedback?
    @State private var sendTask: Task<Void, Never>?

    init(
        track: PlayableTrack, service: AllstarrService, source: ItemFactsConnectionID,
        kind: AllstarrReportKind = .wontPlay, playbackRequestId: String? = nil
    ) {
        self.track = track
        self.service = service
        self.source = source
        self.playbackRequestId = playbackRequestId
        _kind = State(initialValue: kind)
        #if DEBUG
        // `-SongbirdDebugReportSent`: the sheet opens as it looks once a report was sent, for a screenshot. Nothing
        // is sent.
        _sent = State(initialValue: ProcessInfo.processInfo.arguments.contains("-SongbirdDebugReportSent"))
        #endif
    }

    var body: some View {
        ReportProblemContent(
            track: track,
            provider: SongFormatting.provider(
                facts: factsStore?.facts(for: track.id), playback: factsStore?.playback(for: track.id)),
            kind: $kind, details: $details, isSending: isSending, isSent: sent,
            cancel: { dismiss() }, send: send
        )
        #if DEBUG
        .debugRouteLoaded("report-problem")
        #endif
        .interactiveDismissDisabled(isSending)
        .alert(
            feedback?.title ?? "",
            isPresented: Binding(
                get: { feedback != nil }, set: { if !$0 { feedback = nil } }
            )
        ) {
            Button("OK", role: .cancel) { feedback = nil }
        } message: {
            Text(feedback?.message ?? "")
        }
        .onDisappear { sendTask?.cancel() }
        .allstarrSheetTheme(artworkURL: track.artworkURL)
    }

    private func send() {
        guard !isSending, !sent, allstarrRequestIsCurrent(source, accounts: accounts),
            let note = AllstarrPresentation.reportNote(details: details, kind: kind)
        else { return }
        isSending = true
        let suppliedId =
            player?.accountId == source.accountId && player?.currentTrack?.id == track.id ? playbackRequestId : nil
        // The song's latest stream answer carries allstarr's trace id, even when it failed to play.
        let requestId = suppliedId ?? AllstarrPlaybackRequests.latest(for: track.id)
        let selectedKind = kind
        sendTask = Task {
            defer { isSending = false }
            do {
                let receipt = try await service.report(
                    itemId: track.id, kind: selectedKind, note: note, playbackRequestId: requestId
                )
                try Task.checkCancellation()
                guard allstarrRequestIsCurrent(source, accounts: accounts) else { return }
                guard receipt != nil else { throw AllstarrServiceError.unavailable }
                // The checkmark draws itself in Send's place and rests a moment, then the sheet closes, as the other
                // two fixes do.
                sent = true
                AccessibilityNotification.Announcement(String(localized: "Report sent")).post()
                try await Task.sleep(for: .milliseconds(reduceMotion ? 450 : 650))
                guard !Task.isCancelled, allstarrRequestIsCurrent(source, accounts: accounts) else { return }
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, allstarrRequestIsCurrent(source, accounts: accounts) else { return }
                feedback = AllstarrFeedback(
                    title: String(localized: "Couldn't send report"),
                    message: String(localized: "Your details are still here. Try again."))
            }
        }
    }
}

private struct ReportProblemContent: View {
    let track: PlayableTrack
    let provider: AllstarrProvider?
    @Binding var kind: AllstarrReportKind
    @Binding var details: String
    let isSending: Bool
    var isSent = false
    let cancel: @MainActor () -> Void
    let send: @MainActor () -> Void
    @Environment(\.allstarrSheetPalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var titleSize: CGFloat = 16

    private static let detailsEnd = "details-end"

    private var noteIsValid: Bool { AllstarrPresentation.reportNote(details: details, kind: kind) != nil }
    @FocusState private var detailsFocused: Bool

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        songStrip
                            .padding(.top, 10)
                        sectionTitle(String(localized: "WHAT'S WRONG?"))
                        VStack(spacing: 0) {
                            ForEach(AllstarrReportKind.allCases, id: \.rawValue) { option in
                                Button {
                                    kind = option
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: kind == option ? "largecircle.fill.circle" : "circle")
                                            .font(.title3)
                                            .foregroundStyle(palette.primaryText.opacity(kind == option ? 1 : 0.5))
                                            .accessibilityHidden(true)
                                        Text(AllstarrPresentation.reportKindTitle(option))
                                            .font(.body)
                                            .foregroundStyle(palette.primaryText)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 8 : 0)
                                    .frame(minHeight: 44)
                                    .contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(AllstarrPresentation.reportKindTitle(option))
                                .accessibilityAddTraits(kind == option ? .isSelected : [])
                                if option != .other {
                                    // A `Divider` draws a color of its own under any overlay, here almost white.
                                    Rectangle()
                                        .fill(palette.primaryText.opacity(0.15))
                                        .frame(height: 1)
                                        .padding(.leading, 16)
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                        .allstarrGlassCard(cornerRadius: SongbirdRadius.card)
                        .padding(.horizontal, 16)
                        .disabled(isSending)
                        sectionTitle(String(localized: "DETAILS (OPTIONAL)"))
                        TextField(
                            "Stops after 20 seconds every time", text: $details,
                            prompt: Text("Stops after 20 seconds every time").foregroundStyle(
                                palette.primaryText.opacity(0.5)),
                            axis: .vertical
                        )
                        .font(.body)
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(3...6)
                        .focused($detailsFocused)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .wholeBoxStartsTyping { detailsFocused = true }
                        .allstarrGlassCard(cornerRadius: SongbirdRadius.control)
                        .padding(.horizontal, 16)
                        .disabled(isSending)
                        .accessibilityLabel("Details, optional")
                        if !noteIsValid {
                            Text("Keep it under 2,000 characters.")
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .padding(.horizontal, 32)
                                .padding(.top, 8)
                        }
                        Text("Sent to your server's admin with details of what was playing.")
                            .font(.footnote)
                            .foregroundStyle(palette.primaryText.dimmed(SongTintedTheme.grayText))
                            .padding(.horizontal, 32)
                            .padding(.top, 8)
                            .padding(.bottom, 20)
                            .id(Self.detailsEnd)
                    }
                }
                .reportsSheetHeight()
                // The keyboard left one line of the box in sight, under everything typed so far.
                .onScrollGeometryChange(for: CGFloat.self) {
                    $0.contentInsets.bottom
                } action: { before, after in
                    guard detailsFocused, after > before else { return }
                    withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(Self.detailsEnd, anchor: .bottom) }
                }
            }
            .phoneLandscapeReadingWidth()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(String(localized: "Report a Problem", comment: "Title of the song problem report sheet."))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel, action: cancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: send) {
                        AllstarrSavingLabel(title: String(localized: "Send"), isSaving: isSending, isSaved: isSent)
                            // The top bar draws a button's words the same when it can't be used.
                            .opacity(noteIsValid || isSending || isSent ? 1 : 0.4)
                    }
                    .disabled(!noteIsValid)
                    .allowsHitTesting(!isSending && !isSent)
                    .accessibilityLabel(isSent ? String(localized: "Report sent") : String(localized: "Send report"))
                    .accessibilityValue(isSending && !isSent ? String(localized: "Sending") : "")
                }
            }
        }
    }

    private var songStrip: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            ArtworkImage(url: track.artworkURL, cornerRadius: SongbirdRadius.coverRow)
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 1) {
                Text(MediaTitleFormatting.song(track.title))
                    .font(.system(size: titleSize, weight: .semibold))
                Text(
                    [MediaTitleFormatting.artist(track.artist), provider.map { String(localized: "from \($0.name)") }]
                        .compactMap { $0 }.joined(separator: " · ")
                )
                .font(.footnote)
                .foregroundStyle(palette.primaryText.dimmed(SongTintedTheme.grayText))
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .allstarrGlassCard(cornerRadius: SongbirdRadius.card)
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.footnote)
            .foregroundStyle(palette.primaryText.dimmed(SongTintedTheme.grayText))
            .padding(.horizontal, 32)
            .padding(.top, 18)
            .padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
    }
}

#Preview("Report a Problem") {
    ReportProblemContent(
        track: PlayableTrack(id: "song", title: "Two Moons Over Ohio", artist: "Juno Reyes & Ada Mirren"),
        provider: AllstarrProvider(id: "orbit", name: "Orbit", iconURL: nil),
        kind: .constant(.wontPlay), details: .constant(""), isSending: false, cancel: {}, send: {}
    )
    .allstarrSheetPreview()
}

#Preview("Report · Accessibility") {
    ReportProblemContent(
        track: PlayableTrack(id: "song", title: "Two Moons Over Ohio", artist: "Juno Reyes & Ada Mirren"),
        provider: nil, kind: .constant(.wrongLyrics), details: .constant(""), isSending: false, cancel: {}, send: {}
    )
    .allstarrSheetPreview()
    .dynamicTypeSize(.accessibility5)
}
