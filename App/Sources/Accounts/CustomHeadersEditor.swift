import DesignSystem
import SongbirdModels
import SwiftUI

/// The sheet where the listener types the headers a protected address asks for, such as Cloudflare Access service
/// tokens. Sign-in opens it from its Advanced row, before there is an account, and the account page from its
/// Custom Headers row. Something is typed and then sent, so it keeps Cancel at the left and Done at the right.
struct CustomHeadersEditor: View {
    /// Takes what was typed. A thrown error keeps the sheet open and says the headers weren't saved.
    let save: @MainActor (CustomHeaders) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.isOverOnboarding) private var isOverOnboarding
    @State private var rows: [Row]
    /// Values are hidden like passwords until the listener asks to see one.
    @State private var shownValues: Set<UUID> = []
    @State private var isSaving = false
    @State private var failure: String?
    @FocusState private var focusedName: UUID?

    private struct Row: Identifiable {
        let id = UUID()
        var name = ""
        var value = ""
    }

    /// What keeps a row from being sent, and whether it is a mistake or only unfinished.
    private struct Problem {
        let message: String
        let isMistake: Bool
    }

    init(headers: CustomHeaders, save: @escaping @MainActor (CustomHeaders) async throws -> Void) {
        self.save = save
        let rows = headers.entries.map { Row(name: $0.name, value: $0.value) }
        // With no header yet, an empty one is ready to type into.
        _rows = State(initialValue: rows.isEmpty ? [Row()] : rows)
    }

    var body: some View {
        NavigationStack {
            Form {
                ForEach($rows) { $row in
                    Section {
                        TextField("Name", text: $row.name, prompt: prompt("Name"))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.asciiCapable)
                            .focused($focusedName, equals: row.id)
                            .accessibilityLabel("Header name")
                        HStack(spacing: 12) {
                            Group {
                                if shownValues.contains(row.id) {
                                    TextField("Value", text: $row.value, prompt: prompt("Value"))
                                } else {
                                    SecureField("Value", text: $row.value, prompt: prompt("Value"))
                                }
                            }
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityLabel("Header value")
                            Button {
                                if shownValues.remove(row.id) == nil { shownValues.insert(row.id) }
                            } label: {
                                Image(systemName: shownValues.contains(row.id) ? "eye.slash" : "eye")
                                    .frame(width: 44, height: 44)
                                    .contentShape(.rect)
                                    .accessibilityHidden(true)
                            }
                            .padding(.vertical, -11)
                            // Borderless, so the row's other taps still reach the field.
                            .buttonStyle(.borderless)
                            .accessibilityLabel(
                                shownValues.contains(row.id)
                                    ? String(localized: "Hide Value") : String(localized: "Show Value")
                            )
                        }
                        Button("Remove Header", role: .destructive) {
                            shownValues.remove(row.id)
                            rows.removeAll { $0.id == row.id }
                        }
                        .formTone(.warns)
                    } footer: {
                        if let found = problem(with: row) {
                            Text(found.message)
                                .formTone(found.isMistake ? .warns : .explains)
                        }
                    }
                    .disabled(isSaving)
                    .onboardingRows()
                }
                Section {
                    Button("Add Header") {
                        let row = Row()
                        rows.append(row)
                        focusedName = row.id
                    }
                    .formTone(.acts)
                    .disabled(isSaving)
                } footer: {
                    if let failure {
                        Text(failure)
                            .formTone(.warns)
                    } else {
                        Text(
                            "Sent with every request to this server. For servers behind a protected address, such as Cloudflare Access."
                        )
                        .formTone(.explains)
                    }
                }
                .onboardingRows()
            }
            .onboardingForm()
            .reportsSheetHeight()
            .navigationTitle("Custom Headers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        LoadingDots(size: .small)
                            .accessibilityLabel("Saving headers")
                    } else {
                        Button(action: done) { BarButtonLabel("Done") }
                            .disabled(rows.contains { problem(with: $0) != nil })
                    }
                }
            }
        }
        .onboardingBarTint()
        .padSheetShape(.fitted(about: 380))
    }

    /// The system's gray for an empty field is too dark on the setup's violet.
    private func prompt(_ title: LocalizedStringKey) -> Text? {
        isOverOnboarding ? Text(title).foregroundStyle(.onboardingSoft) : nil
    }

    /// Why a row can't be sent as it is. A row with nothing in it is simply left out.
    private func problem(with row: Row) -> Problem? {
        let name = row.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = row.value.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty, value.isEmpty { return nil }
        if name.isEmpty || value.isEmpty {
            return Problem(message: String(localized: "A header needs a name and a value."), isMistake: false)
        }
        switch CustomHeaders.problem(withName: name) {
        case .reserved:
            return Problem(message: String(localized: "Songbird sets \(name) itself."), isMistake: true)
        case .invalid:
            return Problem(
                message: String(localized: "A header name has letters, digits and hyphens, without spaces or colons."),
                isMistake: true
            )
        case nil:
            break
        }
        let earlier = rows.prefix { $0.id != row.id }
        if earlier.contains(where: {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(name) == .orderedSame
        }) {
            return Problem(message: String(localized: "Another header already has this name."), isMistake: true)
        }
        return nil
    }

    private func done() {
        guard !isSaving, !rows.contains(where: { problem(with: $0) != nil }) else { return }
        let headers = CustomHeaders(rows.map { CustomHeader(name: $0.name, value: $0.value) })
        isSaving = true
        failure = nil
        Task {
            do {
                try await save(headers)
                dismiss()
            } catch {
                failure = String(localized: "Couldn't save these headers. Try again.")
                isSaving = false
            }
        }
    }
}

#Preview("Custom headers") {
    CustomHeadersEditor(
        headers: CustomHeaders([
            CustomHeader(name: "CF-Access-Client-Id", value: "example.access"),
            CustomHeader(name: "CF-Access-Client-Secret", value: "example-secret"),
        ])
    ) { _ in }
}

#Preview("Custom headers · None") {
    CustomHeadersEditor(headers: CustomHeaders()) { _ in }
}
