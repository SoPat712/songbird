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
            .padReadingWidth()
        }
        .refreshable { await reload() }
        .phoneLandscapeReadingWidth()
        .settingsTheme()
        .navigationTitle("Listening history imports")
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
    }

    private func importSection(_ entry: AllstarrHistoryImport) -> some View {
        // Only what the server said: a row for something it left out would hold a dash.
        let rows: [(title: String, value: String)] = [
            (String(localized: "Source"), entry.sourceName ?? ListeningImportFormatting.source(entry.format)),
            (String(localized: "Status"), ListeningImportFormatting.status(entry.state)),
            (String(localized: "Plays"), entry.importedRows?.formatted()),
            (String(localized: "Matched"), entry.resolvedRows?.formatted()),
            (String(localized: "Expires"), entry.expiresAt?.formatted(date: .abbreviated, time: .shortened)),
        ].compactMap { row in row.1.map { (row.0, $0) } }
        return SettingsSection(title: entry.displayFileName ?? String(localized: "Import")) {
            if rows.isEmpty {
                SettingsValueRow(title: String(localized: "No details yet"), value: "")
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 { SettingsDivider() }
                SettingsValueRow(title: row.title, value: row.value)
                    .accessibilityElement(children: .combine)
            }
        }
    }

    private var recheckSection: some View {
        SettingsSection(title: String(localized: "Unmatched plays")) {
            Button {
                Task { await recheck() }
            } label: {
                SettingsValueRow(
                    title: String(localized: "Match Again"),
                    value: isRechecking ? String(localized: "Checking…") : ""
                )
            }
            .buttonStyle(.plain)
            .disabled(isRechecking)
            .accessibilityLabel("Match Again")
            .accessibilityValue(isRechecking ? String(localized: "Checking") : "")
            if let result = recheckResult {
                SettingsDivider()
                SettingsValueRow(title: String(localized: "Songs"), value: result.songs?.formatted() ?? "—")
                SettingsDivider()
                SettingsValueRow(
                    title: String(localized: "Not checked yet"), value: result.unchecked?.formatted() ?? "—")
                SettingsDivider()
                SettingsValueRow(title: String(localized: "Unsure"), value: result.doubtful?.formatted() ?? "—")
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
            [{"importId":"history-1","displayFileName":"Listening history.json","preview":{"format":"orbit-extended-streaming-history"},
              "expiresAt":"2026-12-01T12:00:00Z","importedRows":7209,"resolvedRows":7000,"state":3,"jobState":"completed"}]
            """#.utf8))
    NavigationStack {
        ListeningImportsContent(imports: imports, supportsRecheck: true, reload: {}, recheck: {})
    }
}
