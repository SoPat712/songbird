import DesignSystem
import SwiftUI

/// Home's sections as a list: a tick shows or hides one, and the handle moves it. Each change is kept as it is made.
struct HomeEditor: View {
    /// The sections the account's server can fill.
    let available: Set<HomeLoadingSection>
    let accountID: UUID?
    /// What the rows stand on, for a page with a background of its own.
    var rowFill: Color?
    @State private var arrangements = HomeArrangements.shared

    var body: some View {
        let arrangement = arrangements.arrangement(for: accountID)
        List {
            Section {
                ForEach(arrangement.sections(of: available), id: \.self) { section in
                    Toggle(section.title, isOn: isShown(section))
                        .toggleStyle(TickToggleStyle())
                }
                .onMove { offsets, destination in
                    change { $0.move(of: available, from: offsets, to: destination) }
                }
            }
            .listRowBackground(rowFill)
            Section {
                Button("Reset") { arrangements.save(.normal, for: accountID) }
                    .disabled(arrangement == .normal)
            }
            .listRowBackground(rowFill)
        }
        .scrollContentBackground(rowFill == nil ? .automatic : .hidden)
        .animation(.default, value: arrangement)
        .environment(\.editMode, .constant(.active))
        .reportsSheetHeight()
        .navigationTitle("Edit Home")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .tint(SongbirdColor.accent)
    }

    private func isShown(_ section: HomeLoadingSection) -> Binding<Bool> {
        Binding(
            get: { arrangements.arrangement(for: accountID).isShown(section) },
            set: { isShown in change { $0.setShown(section, isShown) } })
    }

    private func change(_ edit: (inout HomeArrangement) -> Void) {
        var arrangement = arrangements.arrangement(for: accountID)
        edit(&arrangement)
        arrangements.save(arrangement, for: accountID)
    }
}

/// The editor over Home, with a ✕ of its own.
struct HomeEditorSheet: View {
    let available: Set<HomeLoadingSection>
    let accountID: UUID?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            HomeEditor(available: available, accountID: accountID)
                .sheetCloseBar { dismiss() }
        }
        .tint(SongbirdColor.accent)
        .padSheetShape(.fitted(about: 480))
        .onChange(of: accountID) { dismiss() }
    }
}

/// A round tick before the name, which leaves the row's end to the handle.
private struct TickToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(configuration.isOn ? SongbirdColor.accent : Color(.tertiaryLabel))
                    .contentTransition(.symbolEffect(.replace))
                configuration.label
                    .foregroundStyle(configuration.isOn ? .primary : .secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}
