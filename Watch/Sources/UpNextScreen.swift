import SwiftUI
import WatchLink

/// The songs after this one; tapping a row plays from there.
struct UpNextScreen: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        let state = model.state
        List {
            if let upNext = state?.upNext, !upNext.isEmpty {
                ForEach(upNext) { entry in
                    Button {
                        model.jump(to: entry)
                    } label: {
                        SongRow(song: entry.song)
                    }
                    .disabled(!model.isReachable)
                }
                if let state, state.upNextCount > upNext.count {
                    Text("^[\(state.upNextCount - upNext.count) more song](inflect: true)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                }
            } else {
                Text("Nothing up next")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
            }
        }
        .navigationTitle("Up Next")
    }
}
