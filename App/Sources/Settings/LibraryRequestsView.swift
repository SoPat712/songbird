import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI
import UIKit

/// Settings › Library requests: the streaming songs and albums this listener added to the library or
/// asked for, how far each has got, and Cancel for those still on their way. An admin approves or declines
/// requests in allstarr's web dashboard; Songbird only shows the answer. The You sheet shows the row only when
/// allstarr offers library additions.
struct LibraryRequestsView: View {
    @Environment(AccountManager.self) private var accounts
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @State private var cancelling: Set<String> = []
    @State private var cancelError: String?

    var body: some View {
        let store = factsStore
        LibraryRequestsContent(
            additions: store?.libraryAdditions,
            hasError: store?.libraryAdditionsFailed ?? false,
            isAvailable: accounts.currentCapabilities?.supports(.libraryAdditions) == true,
            requiresApproval: accounts.currentCapabilities?.libraryAdditions?.requiresApproval == true,
            cancelling: cancelling,
            cancel: cancel,
            reload: { await store?.refreshLibraryAdditions() }
        )
        // The store keeps the list current from allstarr's events; opening the page checks it once more.
        .task(id: store?.generation) {
            await store?.refreshLibraryAdditions()
            #if DEBUG
            UITestRouteSession.shared.loaded("settings-library-requests")
            #endif
        }
        .onChange(of: accounts.currentAccountId) {
            cancelling = []
            cancelError = nil
        }
        .alert(
            "Couldn't cancel",
            isPresented: Binding(
                get: { cancelError != nil },
                set: { if !$0 { cancelError = nil } }
            )
        ) {
            Button("OK", role: .cancel) { cancelError = nil }
        } message: {
            Text(cancelError ?? "")
        }
    }

    private func cancel(_ addition: AllstarrLibraryAddition) {
        guard let store = factsStore, !cancelling.contains(addition.id) else { return }
        let generation = store.generation
        cancelling.insert(addition.id)
        Task {
            defer { cancelling.remove(addition.id) }
            do {
                try await store.cancelLibraryAddition(addition)
                guard store.generation == generation,
                    store.libraryState(for: addition.itemId)?.state == .notAdded
                else { return }
                UIAccessibility.post(
                    notification: .announcement,
                    argument: String(localized: "Cancelled \(LibraryAdditionPresentation.title(addition)).")
                )
            } catch {
                guard store.generation == generation else { return }
                switch error as? AllstarrServiceError {
                case .notFound?:
                    break
                case .conflict?:
                    cancelError = String(localized: "Someone else started this addition")
                case .server(let status, _, let message?)? where status == 400 || status == 409:
                    cancelError = message
                default:
                    cancelError = String(localized: "Check your connection and try again.")
                }
            }
        }
    }
}

private struct LibraryRequestsContent: View {
    /// Nil until the first list arrives.
    let additions: [AllstarrLibraryAddition]?
    let hasError: Bool
    var isAvailable = true
    let requiresApproval: Bool
    let cancelling: Set<String>
    let cancel: @MainActor (AllstarrLibraryAddition) -> Void
    let reload: @MainActor @Sendable () async -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                BrowseContentTitle(title: String(localized: "Library requests"))
                content
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
        }
        .refreshable { await reload() }
        // A finished add moves from In progress to Done, and a cancelled one leaves, instead of popping.
        .animation(reduceMotion ? nil : SongbirdMotion.list, value: additions?.map { [$0.id, $0.state.rawValue] })
        .phoneLandscapeReadingWidth()
        .settingsTheme()
        .navigationTitle("Library requests")
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
    }

    @ViewBuilder
    private var content: some View {
        if !isAvailable {
            ContentUnavailableView {
                Label("Library requests aren't available", systemImage: "tray")
            } description: {
                Text("Your server no longer offers library requests.")
            }
        } else if let additions, !additions.isEmpty {
            let open = additions.filter(\.isOpen)
            let done = additions.filter { !$0.isOpen }
            if !open.isEmpty {
                SettingsSection(
                    title: String(localized: "In progress"),
                    footer: requiresApproval
                        ? String(localized: "Your server's admin approves requests in allstarr's dashboard.") : nil
                ) {
                    rows(open)
                }
            }
            if !done.isEmpty {
                SettingsSection(
                    title: String(localized: "Done", comment: "Library adds and requests that have finished.")
                ) {
                    rows(done)
                }
            }
            if hasError {
                Text("Couldn't refresh. Pull down to try again.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
            }
        } else if additions == nil, !hasError {
            loading
        } else if hasError {
            failure
        } else {
            empty
        }
    }

    private func rows(_ items: [AllstarrLibraryAddition]) -> some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, addition in
            if index > 0 { SettingsDivider() }
            LibraryRequestRow(addition: addition, isCancelling: cancelling.contains(addition.id)) {
                cancel(addition)
            }
        }
    }

    private var loading: some View {
        VStack(spacing: 10) {
            LoadingDots()
            Text("Loading library requests")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.6))
                .multilineTextAlignment(.center)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading library requests")
        .frame(maxWidth: .infinity, minHeight: 88)
    }

    private var failure: some View {
        SettingsCard {
            InlineLoadError(
                message: String(localized: "Couldn't load library requests"),
                spokenRetryLabel: String(localized: "Try loading library requests again"), retry: { await reload() }
            )
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 4)
        }
    }

    private var empty: some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 4) {
                SettingsRowText(text: String(localized: "Nothing added or requested yet"))
                Text(
                    "Add a streaming song or album to your library from its menu, or request it, and it shows up here."
                )
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
        .accessibilityElement(children: .combine)
    }
}

/// One add or request: what it's for, how far it's got (with a bar while adding), and Cancel while it's open.
private struct LibraryRequestRow: View {
    let addition: AllstarrLibraryAddition
    let isCancelling: Bool
    let cancel: @MainActor () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            HStack(alignment: .top, spacing: 12) {
                SettingsSymbol(name: addition.unit == .album ? "square.stack" : "music.note")
                details
            }
            .accessibilityElement(children: .combine)
            if addition.isOpen {
                cancelButton
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minHeight: 58)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            SettingsRowText(text: LibraryAdditionPresentation.title(addition))
            Text(LibraryAdditionPresentation.subtitle(addition))
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)
            Text(status)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.opacity)
            if addition.state == .adding, let progress = addition.progress, progress.isFinite {
                // The state line above says the percentage, so VoiceOver skips the bar.
                ProgressView(value: min(1, max(0, progress)))
                    .tint(SongbirdColor.accent)
                    .animation(reduceMotion ? nil : .smooth, value: progress)
                    .accessibilityHidden(true)
            }
            if let note = addition.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                Text("Your note: \(note)")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var status: String {
        let title = LibraryAdditionPresentation.rowStatus(addition)
        guard addition.state == .declined || addition.state == .needsLook,
            let reason = addition.reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty
        else { return title }
        return "\(title) · \(reason)"
    }

    private var cancelButton: some View {
        Button(action: cancel) {
            Group {
                if isCancelling {
                    LoadingDots(size: .small)
                } else {
                    Text("Cancel")
                        .font(.subheadline)
                }
            }
            .frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.borderless)
        .disabled(isCancelling)
        .accessibilityLabel(String(localized: "Cancel \(LibraryAdditionPresentation.title(addition))"))
        .accessibilityValue(isCancelling ? String(localized: "Cancelling") : "")
    }
}

#Preview("Library requests") {
    NavigationStack {
        LibraryRequestsContent(
            additions: [
                AllstarrLibraryAddition(
                    id: "a1", kind: .addition, itemId: "ext-northern-glass", unit: .album, state: .adding,
                    progress: 0.4, title: "Northern Glass", artist: "Vale Static"
                ),
                AllstarrLibraryAddition(
                    id: "r1", kind: .request, itemId: "ext-two-moons", unit: .song, state: .requested,
                    note: "For the road trip", title: "Two Moons Over Ohio", artist: "Juno Reyes"
                ),
                AllstarrLibraryAddition(
                    id: "a2", kind: .addition, itemId: "ext-paper-moons", unit: .album, state: .needsLook,
                    title: "Paper Moons", artist: "Juno Reyes",
                    songs: [
                        .init(itemId: "ext-paper-1", state: .needsLook), .init(itemId: "ext-paper-2", state: .added),
                    ]
                ),
                AllstarrLibraryAddition(
                    id: "r2", kind: .request, itemId: "ext-quiet-hours", unit: .song, state: .declined,
                    title: "Quiet Hours", artist: "Ada Mirren"
                ),
            ],
            hasError: false, requiresApproval: true, cancelling: [], cancel: { _ in }, reload: {}
        )
    }
}

#Preview("Library requests · Empty") {
    NavigationStack {
        LibraryRequestsContent(
            additions: [], hasError: false, requiresApproval: false, cancelling: [], cancel: { _ in }, reload: {}
        )
    }
    .dynamicTypeSize(.accessibility3)
}
