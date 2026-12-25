import DesignSystem
import StoreKit
import SwiftUI

/// Finishes verified tips for the lifetime of the app, including approvals that arrive after the page closes.
@MainActor
@Observable
final class TipTransactions {
    static let shared = TipTransactions()
    private(set) var lastFinishedID: UInt64?
    @ObservationIgnored private var updates: Task<Void, Never>?

    private init() {}

    func start() {
        guard updates == nil else { return }
        updates = Task {
            for await verification in Transaction.updates {
                await finish(verification)
            }
        }
        Task {
            for await verification in Transaction.unfinished {
                await finish(verification)
            }
        }
    }

    private func finish(_ verification: VerificationResult<StoreKit.Transaction>) async {
        guard case .verified(let transaction) = verification,
            TipJar.productIDs.contains(transaction.productID)
        else { return }
        await transaction.finish()
        lastFinishedID = transaction.id
    }
}

/// The optional tip jar: consumable tips that unlock nothing, since no feature is gated. Product ids are
/// created in App Store Connect; until they exist the page says tips aren't available instead of failing.
@MainActor
@Observable
final class TipJar {
    /// Smallest to largest. Create these consumables in App Store Connect with the same ids.
    nonisolated static let productIDs = [
        "me.joshpatra.songbird.tip.small", "me.joshpatra.songbird.tip.medium", "me.joshpatra.songbird.tip.large",
    ]

    enum Phase: Equatable {
        case loading
        case ready
        case unavailable
        case purchasing(String)
        case thanked
        /// Ask to Buy, or a bank's own check: the tip is decided elsewhere, maybe much later.
        case waiting
        case failed(String)
    }

    private(set) var products: [Product] = []
    private(set) var phase = Phase.loading
    private(set) var isPurchasing = false

    #if DEBUG
    /// Shows the tips with made-up prices, as a simulator has no App Store to ask; nothing can be bought.
    private static let showsSamplePrices = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugTipPrices")
    #endif

    func load() async {
        #if DEBUG
        if Self.showsSamplePrices {
            phase = .ready
            return
        }
        #endif
        phase = .loading
        do {
            let found = try await Product.products(for: Self.productIDs)
            products = found.sorted { $0.price < $1.price }
            phase = products.isEmpty ? .unavailable : .ready
        } catch {
            phase = .unavailable
        }
    }

    /// A tip's price in the listener's own currency, or nil while the App Store doesn't offer it.
    func price(of productID: String) -> String? {
        #if DEBUG
        if Self.showsSamplePrices {
            return [Self.productIDs[0]: "$0.99", Self.productIDs[1]: "$4.99", Self.productIDs[2]: "$9.99"][productID]
        }
        #endif
        return products.first { $0.id == productID }?.displayPrice
    }

    func buy(_ productID: String) async {
        guard let product = products.first(where: { $0.id == productID }) else { return }
        await buy(product)
    }

    func buy(_ product: Product) async {
        guard !isPurchasing else { return }
        isPurchasing = true
        defer { isPurchasing = false }
        phase = .purchasing(product.id)
        do {
            switch try await product.purchase() {
            case .success(let verification):
                if case .verified(let transaction) = verification {
                    await transaction.finish()
                    phase = .thanked
                } else {
                    phase = .failed(String(localized: "The App Store couldn't confirm that tip."))
                }
            case .pending:
                // Ask to Buy or a bank check: the app's transaction listener finishes it later.
                phase = .waiting
            case .userCancelled:
                phase = .ready
            @unknown default:
                phase = .ready
            }
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    /// Thanks for a tip approved while this page is open, without interrupting another purchase.
    func receivedTip() {
        if !isPurchasing { phase = .thanked }
    }
}

/// Settings › Tip jar: a short thank-you note and three tips, all optional.
struct TipJarView: View {
    @State private var jar = TipJar()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                BrowseContentTitle(title: String(localized: "Tip jar"))
                Text(
                    "Songbird is free, with every feature for everyone. If it's become your music app, a tip helps keep it going."
                )
                .font(.body)
                .foregroundStyle(.white.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true)
                content
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
            .animation(reduceMotion ? nil : SongbirdMotion.large, value: jar.phase)
            .padReadingWidth()
        }
        .phoneLandscapeReadingWidth()
        .settingsTheme()
        .navigationTitle("Tip jar")
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
        .task { await jar.load() }
        .onChange(of: TipTransactions.shared.lastFinishedID) { jar.receivedTip() }
    }

    @ViewBuilder
    private var content: some View {
        switch jar.phase {
        case .loading:
            LoadingDots()
                .frame(maxWidth: .infinity, minHeight: 120)
                .accessibilityLabel("Loading tips")
        case .unavailable:
            SettingsCard {
                Text("Tips aren't available right now. Thank you for thinking of it!")
                    .font(.subheadline)
                    .foregroundStyle(Color.white.dimmed(0.7))
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .waiting:
            SettingsCard {
                Text("Your tip is waiting for approval. There's nothing more to do here. Thank you!")
                    .font(.subheadline)
                    .foregroundStyle(Color.white.dimmed(0.7))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .thanked:
            SettingsCard {
                VStack(spacing: 10) {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(SongbirdColor.accent)
                        .symbolEffect(.bounce, options: .nonRepeating, isActive: !reduceMotion)
                        .accessibilityHidden(true)
                    Text("Thank you!")
                        .font(.title3.bold())
                    Text("Your tip means a lot.")
                        .font(.subheadline)
                        .foregroundStyle(Color.white.dimmed(0.7))
                }
                .padding(24)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
        case .ready, .purchasing, .failed:
            SettingsCard {
                ForEach(Array(jar.products.enumerated()), id: \.element.id) { index, product in
                    if index > 0 { SettingsDivider() }
                    tipRow(product)
                }
            }
            if case .failed(let message) = jar.phase {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(SongbirdColor.destructiveOnTint)
                    .padding(.horizontal, 16)
            }
        }
    }

    private func tipRow(_ product: Product) -> some View {
        let isBuying = jar.phase == .purchasing(product.id)
        return Button {
            Task { await jar.buy(product) }
        } label: {
            HStack(spacing: 12) {
                SettingsSymbol(name: "heart")
                VStack(alignment: .leading, spacing: 1) {
                    SettingsRowText(text: product.displayName)
                    if !product.description.isEmpty {
                        Text(product.description)
                            .font(.footnote)
                            .foregroundStyle(Color.white.dimmed(0.6))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if isBuying {
                    LoadingDots(size: .small)
                } else {
                    Text(product.displayPrice)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(SongbirdColor.accent)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: 52)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(jar.isPurchasing)
        .accessibilityLabel("\(product.displayName), \(product.displayPrice)")
        .accessibilityHint("Leaves a tip")
    }
}
