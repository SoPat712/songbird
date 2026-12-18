import DesignSystem
import Observation
import ServerKit
import SongbirdModels
import SwiftUI

/// History imports offered by the connected allstarr server.
struct ListeningImportsView: View {
    @Environment(AccountManager.self) private var accounts
    @State private var model = ListeningImportsModel()

    var body: some View {
        let source = ItemFactsConnectionID(
            accountId: accounts.currentAccountId, connection: accounts.currentConnection,
            capabilities: accounts.currentCapabilities
        )
        let client = accounts.currentConnection.flatMap {
            AllstarrHistoryImports(connection: $0, capabilities: accounts.currentCapabilities)
        }
        let isCurrent = model.source == source
        ListeningImportsContent(
            imports: isCurrent ? model.imports : nil, isAvailable: client != nil,
            hasError: isCurrent && model.hasError,
            supportsRecheck: client?.supportsRecheck == true,
            isRechecking: isCurrent && model.isRechecking,
            recheckResult: isCurrent ? model.recheckResult : nil,
            recheckFailed: isCurrent && model.recheckFailed,
            reload: { await model.load(client, source: source) },
            recheck: {
                guard let client else { return }
                await model.recheck(client, source: source)
            }
        )
        .task(id: source) { await model.load(client, source: source) }
    }
}

/// A Settings row whose count follows the same lenient import list as the status page.
struct ListeningImportsSettingsRow: View {
    let client: AllstarrHistoryImports
    @Environment(AccountManager.self) private var accounts
    @State private var model = ListeningImportsModel()

    var body: some View {
        let source = ItemFactsConnectionID(
            accountId: accounts.currentAccountId, connection: accounts.currentConnection,
            capabilities: accounts.currentCapabilities
        )
        let count = model.source == source ? model.imports?.count : nil
        // Inflection only happens through AttributedString; a plain String showed the markup itself.
        let value = count.map { String(AttributedString(localized: "^[\($0) import](inflect: true)").characters) } ?? ""
        NavigationLink {
            ListeningImportsView()
        } label: {
            SettingsValueRow(
                title: String(localized: "Listening history imports"), value: value,
                showsDisclosure: true, symbol: "clock.arrow.circlepath"
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Listening history imports")
        .accessibilityValue(value)
        .task(id: source) { await model.load(client, source: source) }
    }
}

@MainActor
@Observable
private final class ListeningImportsModel {
    private(set) var source: ItemFactsConnectionID?
    private(set) var imports: [AllstarrHistoryImport]?
    private(set) var hasError = false
    private(set) var isRechecking = false
    private(set) var recheckResult: AllstarrHistoryRecheck?
    private(set) var recheckFailed = false
    private var loadID = UUID()

    func load(_ client: AllstarrHistoryImports?, source: ItemFactsConnectionID) async {
        if self.source != source {
            imports = nil
            recheckResult = nil
            recheckFailed = false
            isRechecking = false
        }
        self.source = source
        let load = UUID()
        loadID = load
        hasError = false
        guard let client else { return }
        do {
            let answer = try await client.imports()
            guard self.source == source, loadID == load, !Task.isCancelled else { return }
            imports = answer
        } catch {
            guard self.source == source, loadID == load, !Task.isCancelled else { return }
            hasError = true
        }
    }

    func recheck(_ client: AllstarrHistoryImports, source: ItemFactsConnectionID) async {
        guard self.source == source, !isRechecking else { return }
        isRechecking = true
        recheckFailed = false
        do {
            let result = try await client.recheck()
            guard self.source == source else { return }
            recheckResult = result
            isRechecking = false
            await load(client, source: source)
        } catch {
            guard self.source == source else { return }
            isRechecking = false
            recheckFailed = true
        }
    }
}

private struct ListeningImportsContent: View {
    let imports: [AllstarrHistoryImport]?
    var isAvailable = true
    var hasError = false
    var supportsRecheck = false
    var isRechecking = false
    var recheckResult: AllstarrHistoryRecheck? = nil
    var recheckFailed = false
    let reload: @MainActor () async -> Void
    let recheck: @MainActor () async -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                BrowseContentTitle(title: String(localized: "Listening history imports"))
                if !isAvailable {
                    message(String(localized: "Listening history imports aren't available"))
                } else {
                    if let imports {
                        if imports.isEmpty {
                            message(String(localized: "No listening history imports yet"))
                        }
                        ForEach(Array(imports.enumerated()), id: \.offset) { _, entry in
                            importSection(entry)
                        }
                    } else if !hasError {
                        LoadingDots()
                            .frame(maxWidth: .infinity, minHeight: 88)
                            .accessibilityLabel("Loading listening history imports")
                    }
                    if hasError {
                        SettingsCard {
                            InlineLoadError(
                                message: String(localized: "Couldn't load imports"),
                                spokenRetryLabel: String(localized: "Try loading listening history imports again"),
                                retry: { await reload() }
                            )
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 14)
                            .padding(.top, 12)
                            .padding(.bottom, 4)
                        }
                    }
                    if supportsRecheck { recheckSection }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
        }
        .refreshable { await reload() }
        .phoneLandscapeReadingWidth()
        .settingsTheme()
        .navigationTitle("Listening history imports")
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
    }

    private func importSection(_ entry: AllstarrHistoryImport) -> some View {
        SettingsSection(title: entry.displayFileName ?? entry.importId ?? String(localized: "Import")) {
            SettingsValueRow(title: String(localized: "Source"), value: entry.format ?? "—")
            SettingsDivider()
            SettingsValueRow(
                title: String(localized: "Expires"),
                value: entry.expiresAt?.formatted(date: .abbreviated, time: .shortened) ?? "—"
            )
            SettingsDivider()
            SettingsValueRow(title: String(localized: "Plays"), value: entry.importedRows?.formatted() ?? "—")
            SettingsDivider()
            SettingsValueRow(title: String(localized: "Matched"), value: entry.resolvedRows?.formatted() ?? "—")
            SettingsDivider()
            SettingsValueRow(title: String(localized: "State"), value: entry.state ?? "—")
            if let jobState = entry.jobState {
                SettingsDivider()
                SettingsValueRow(title: String(localized: "Job state"), value: jobState)
            }
        }
    }

    private var recheckSection: some View {
        SettingsSection(title: String(localized: "Unmatched plays")) {
            Button {
                Task { await recheck() }
            } label: {
                SettingsValueRow(
                    title: String(localized: "Check Unmatched Plays Again"),
                    value: isRechecking ? String(localized: "Checking…") : ""
                )
            }
            .buttonStyle(.plain)
            .disabled(isRechecking)
            .accessibilityLabel("Check Unmatched Plays Again")
            .accessibilityValue(isRechecking ? String(localized: "Checking") : "")
            if let result = recheckResult {
                SettingsDivider()
                SettingsValueRow(title: String(localized: "Songs"), value: result.songs?.formatted() ?? "—")
                SettingsDivider()
                SettingsValueRow(title: String(localized: "Unchecked"), value: result.unchecked?.formatted() ?? "—")
                SettingsDivider()
                SettingsValueRow(title: String(localized: "Doubtful"), value: result.doubtful?.formatted() ?? "—")
                SettingsDivider()
                SettingsValueRow(
                    title: String(localized: "Doubtful plays"), value: result.doubtfulPlays?.formatted() ?? "—")
            }
            if recheckFailed {
                SettingsDivider()
                SettingsValueRow(title: String(localized: "Couldn't check plays. Try again."), value: "")
            }
        }
    }

    private func message(_ text: String) -> some View {
        SettingsCard {
            SettingsValueRow(title: text, value: "")
        }
    }
}

#Preview("Listening history imports") {
    let imports = try? JSONDecoder().decode(
        [AllstarrHistoryImport].self,
        from: Data(
            #"""
            [{"importId":"history-1","displayFileName":"Listening history.json","preview":{"format":"spotify"},
              "expiresAt":"2026-12-01T12:00:00Z","importedRows":7209,"resolvedRows":7000,"state":2,"jobState":"completed"}]
            """#.utf8))
    NavigationStack {
        ListeningImportsContent(imports: imports, supportsRecheck: true, reload: {}, recheck: {})
    }
}
