import SwiftUI
import WatchLink

@main
struct SongbirdWatchApp: App {
    @State private var model = WatchModel(source: Self.source)
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            WatchRootView()
                .environment(model)
                .tint(.songbirdAccent)
                .task {
                    model.start()
                    #if DEBUG
                    WatchDebugScreen.launched?.open(model)
                    #endif
                }
                .onChange(of: scenePhase) { _, phase in
                    // A Watch app wakes with whatever context arrived while it slept; ask for the latest too.
                    if phase == .active { model.becameActive() }
                }
        }
        .backgroundTask(.watchConnectivity) { [model] in await model.receiveInBackground() }
    }

    private static var source: any WatchMusicSource {
        #if DEBUG
        if let screen = WatchDebugScreen.launched { return screen.source }
        #endif
        return PhoneLink()
    }
}

/// Now Playing and Lyrics side by side, with the library, collections and Up next pushed over them; a calm
/// message instead when the iPhone isn't set up or can't be reached.
struct WatchRootView: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        @Bindable var model = model
        if let state = model.state {
            if state.account == .signedOut {
                UnavailableView(
                    title: String(localized: "Sign in on your iPhone"),
                    message: String(localized: "Open Songbird on your iPhone and sign in to your music server.")
                )
            } else {
                NavigationStack(path: $model.path) {
                    TabView(selection: $model.page) {
                        NowPlayingScreen().tag(WatchPage.nowPlaying)
                        LyricsScreen().tag(WatchPage.lyrics)
                    }
                    .tabViewStyle(.page)
                    .background {
                        if WatchCoverColors.isShown {
                            WatchCoverColors(url: model.isStarting ? nil : model.nowPlaying?.song.artwork)
                        }
                    }
                    .navigationTitle {
                        Text("Songbird").foregroundStyle(WatchCoverColors.isShown ? Color.white : .songbirdAccent)
                    }
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Library", systemImage: "music.note.list") { model.path.append(.library) }
                                .tint(nil)
                                .foregroundStyle(WatchCoverColors.symbols)
                        }
                        if model.page == .nowPlaying, !model.isStarting, let now = model.nowPlaying {
                            NowPlayingToolbar(now: now, isFocused: model.path.isEmpty, model: model)
                        }
                    }
                    .navigationDestination(for: WatchRoute.self) { route in
                        switch route {
                        case .library: LibraryScreen()
                        case .list(let list): BrowseListScreen(list: list)
                        case .collection(let collection): CollectionScreen(collection: collection)
                        case .upNext: UpNextScreen()
                        }
                    }
                }
            }
        } else if !model.isSettled {
            ProgressView()
        } else {
            UnavailableView(
                title: String(localized: "Open Songbird on your iPhone"),
                message: String(
                    localized: "Songbird on your Watch plays through your iPhone. Keep it nearby with Songbird set up.")
            )
        }
    }
}

struct UnavailableView: View {
    let title: String
    let message: String
    @Environment(WatchModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Image(systemName: "iphone")
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.headline)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Try Again") { model.refresh() }
                    .padding(.top, 4)
            }
            .multilineTextAlignment(.center)
            .scenePadding(.horizontal)
        }
    }
}
