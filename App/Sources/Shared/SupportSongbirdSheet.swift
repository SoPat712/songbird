import DesignSystem
import SwiftUI

struct SupportSongbirdSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedTier = TipTier.medium
    @State private var jar = TipJar()
    @State private var contentHeight: CGFloat = 420

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                heart

                Text("Support Songbird")
                    .font(.title2.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 14)
                    .accessibilityAddTraits(.isHeader)

                Text("Made by one person. No ads, no tracking. A tip helps keep it going.")
                    .font(.subheadline)
                    .foregroundStyle(Color.white.dimmed(0.7))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                    .padding(.horizontal, 12)

                tips
                    .padding(.top, 22)

                Text("Thank you for listening.")
                    .font(.footnote)
                    .foregroundStyle(Color.white.dimmed(0.5))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 14)
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            // The same 16 points at the sides as a Settings page, and room for the grabber above the heart.
            .padding(.horizontal, 16)
            .padding(.top, 30)
            // An iPad's sheet has no home bar under its last line to leave room for.
            .padding(.bottom, ThisDevice.isPad ? 26 : 12)
            .phoneLandscapeReadingWidth()
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                contentHeight = $0
            }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .reportsSheetHeight()
        .overlay(alignment: .topTrailing) {
            closeButton
                .padding(12)
        }
        // The sheet is as tall as what it holds: at a fixed 480 points the thank-you sat alone under a gap, and the
        // plain glass turned grey over a dark page (it had lost Songbird's styling).
        // It now wears the song's colors, as the Settings sheet does.
        .settingsSheetTheme()
        .task { await jar.load() }
        .onChange(of: TipTransactions.shared.lastFinishedID) { jar.receivedTip() }
        .animation(reduceMotion ? nil : SongbirdMotion.large, value: jar.phase)
        .sheetShape(
            phone: dynamicTypeSize.isAccessibilitySize || isPhoneLandscape ? [.large] : [.height(contentHeight)],
            pad: .fitted(about: 420)
        )
    }

    private var heart: some View {
        Image(systemName: "heart.fill")
            .font(.title2)
            // A mark in a fixed circle: grown with accessibility text it covered the circle it sits in.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(SongbirdColor.onAccent)
            .frame(width: 56, height: 56)
            .background(SongbirdColor.accent, in: .circle)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var tips: some View {
        switch jar.phase {
        case .loading:
            LoadingDots()
                .frame(maxWidth: .infinity, minHeight: 158)
                .accessibilityLabel("Loading tips")
        case .unavailable:
            Text("Tips aren't available right now. Thank you for thinking of it!")
                .font(.subheadline)
                .foregroundStyle(Color.white.dimmed(0.7))
                .fixedSize(horizontal: false, vertical: true)
                .padding(14)
                .frame(maxWidth: .infinity)
                .settingsSurface(cornerRadius: SongbirdRadius.control, usesGlass: false)
        case .waiting:
            Text("Your tip is waiting for approval. There's nothing more to do here. Thank you!")
                .font(.subheadline)
                .foregroundStyle(Color.white.dimmed(0.7))
                .fixedSize(horizontal: false, vertical: true)
                .padding(14)
                .frame(maxWidth: .infinity)
                .settingsSurface(cornerRadius: SongbirdRadius.control, usesGlass: false)
        case .thanked:
            Label("Thank you! Your tip means a lot.", systemImage: "checkmark.circle.fill")
                .font(.body.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 96)
        case .ready, .purchasing, .failed:
            VStack(spacing: 12) {
                tiers
                tipButton
                if case .failed(let message) = jar.phase {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(SongbirdColor.destructiveOnTint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var tiers: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))

        return layout {
            ForEach(TipTier.allCases.filter { jar.price(of: $0.productID) != nil }, id: \.self) { tier in
                tipTile(tier)
            }
        }
    }

    private func tipSymbol(_ tier: TipTier, selected: Bool) -> some View {
        Image(systemName: tier.symbol)
            .font(.title3.weight(.semibold))
            .foregroundStyle(selected ? SongbirdColor.accent : .white)
            .frame(height: 28)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func tipWords(_ tier: TipTier) -> some View {
        Text(tier.name)
            .font(.subheadline.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
        Text(jar.price(of: tier.productID) ?? "")
            .font(.caption)
            .foregroundStyle(Color.white.dimmed(0.6))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func tipTile(_ tier: TipTier) -> some View {
        let selected = selectedTier == tier
        return Button {
            withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.8)) {
                selectedTier = tier
            }
        } label: {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    // The name and price share a column beside the symbol: three across, at the largest
                    // sizes both broke mid-word ("Medi/um").
                    HStack(spacing: 12) {
                        tipSymbol(tier, selected: selected)
                        VStack(alignment: .leading, spacing: 2) { tipWords(tier) }
                        Spacer(minLength: 0)
                    }
                } else {
                    VStack(spacing: 4) {
                        tipSymbol(tier, selected: selected)
                        tipWords(tier)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: dynamicTypeSize.isAccessibilitySize ? 64 : 96)
            .background(
                SongbirdColor.accent.opacity(selected ? 0.16 : 0), in: .rect(cornerRadius: SongbirdRadius.control)
            )
            .contentShape(.rect(cornerRadius: SongbirdRadius.control))
        }
        .buttonStyle(.plain)
        // The cards Settings is made of, with the accent around the chosen one.
        .settingsSurface(cornerRadius: SongbirdRadius.control, usesGlass: false)
        .overlay {
            RoundedRectangle(cornerRadius: SongbirdRadius.control)
                .strokeBorder(SongbirdColor.accent.opacity(selected ? 0.9 : 0), lineWidth: 1.5)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(tier.name), \(jar.price(of: tier.productID) ?? "")")
        .disabled(jar.isPurchasing)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var tipButton: some View {
        Button {
            Task { await jar.buy(selectedTier.productID) }
        } label: {
            if jar.isPurchasing {
                LoadingDots(size: .small, color: SongbirdColor.onAccent)
            } else {
                Text("Leave a Tip")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .buttonStyle(.songbirdPrimary)
        .padButtonWidth()
        .disabled(jar.isPurchasing || jar.price(of: selectedTier.productID) == nil)
        .accessibilityValue(jar.price(of: selectedTier.productID) ?? "")
    }

    private var closeButton: some View {
        SheetCloseButton { dismiss() }
    }

    private enum TipTier: CaseIterable, Hashable {
        case small, medium, big

        var name: String {
            switch self {
            case .small: String(localized: "Small")
            case .medium: String(localized: "Medium")
            case .big: String(localized: "Big")
            }
        }

        var symbol: String {
            switch self {
            case .small: "music.note"
            case .medium: "music.note.list"
            case .big: "star.fill"
            }
        }

        var productID: String {
            switch self {
            case .small: TipJar.productIDs[0]
            case .medium: TipJar.productIDs[1]
            case .big: TipJar.productIDs[2]
            }
        }
    }
}

#Preview("Support Songbird") {
    Color(.secondarySystemBackground)
        .sheet(isPresented: .constant(true)) {
            SupportSongbirdSheet()
        }
}

#Preview("Support Songbird — Dark") {
    Color(.secondarySystemBackground)
        .sheet(isPresented: .constant(true)) {
            SupportSongbirdSheet()
        }
        .preferredColorScheme(.dark)
}

#Preview("Support Songbird — Accessibility") {
    Color(.secondarySystemBackground)
        .sheet(isPresented: .constant(true)) {
            SupportSongbirdSheet()
                .environment(\.dynamicTypeSize, .accessibility5)
        }
}
