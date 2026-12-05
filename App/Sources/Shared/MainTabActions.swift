import AVKit
import DesignSystem
import ServerKit
import SwiftUI
import UIKit

/// The shared route, support and You sheet actions on the main tabs.
struct MainTabActions: View {
    let showYou: @MainActor () -> Void
    @Environment(AccountManager.self) private var accounts
    @State private var showsSupport = false

    var body: some View {
        HStack(spacing: 2) {
            PlayOnButton(color: .primary, showsDeviceName: false)
                .frame(minWidth: 44, minHeight: 44)

            Button { showsSupport = true } label: {
                Image(systemName: "cup.and.saucer")
                    .font(.body)
                    .frame(width: 44, height: 44)
                    .contentShape(.circle)
            }
            .accessibilityLabel("Support Songbird")

            Button(action: showYou) {
                InitialAvatar(
                    name: accounts.currentAccount?.userName ?? "?",
                    imageURL: accounts.currentAccountId.flatMap { accounts.userImageURL(for: $0) },
                    size: 34
                )
                .frame(width: 44, height: 44)
                .contentShape(.circle)
            }
            .accessibilityLabel("Account, \(accounts.currentAccount?.userName ?? String(localized: "Accounts"))")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .padding(3)
        .glassEffect(.regular, in: .capsule)
        .task(id: accounts.currentAccountId) {
            if let id = accounts.currentAccountId { await accounts.loadUserImage(for: id) }
        }
        .sheet(isPresented: $showsSupport) {
            SupportSongbirdSheet()
                #if DEBUG
                .onAppear { UITestRouteSession.shared.loaded("support") }
                #endif
        }
        #if DEBUG
        .task { if UITestSupport.route?.name == "support" { showsSupport = true } }
        #endif
    }
}

/// The system audio route picker shared by browsing and Now Playing.
struct AirPlayRoutePicker: UIViewRepresentable {
    let color: Color
    var label = String(localized: "AirPlay")

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = false
        view.accessibilityLabel = label
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {
        view.tintColor = UIColor(color)
        view.activeTintColor = UIColor(SongbirdColor.accent)
        view.accessibilityLabel = label
    }
}

