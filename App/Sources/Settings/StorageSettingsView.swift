import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI

struct StorageSettingsView: View {
    @Environment(AccountManager.self) private var accounts
    @State private var downloads = DownloadManager.shared
    @State private var usage = StorageUsage()
    @AppStorage(SongCacheLimit.defaultsKey) private var songLimit = SongCacheLimit.standard
    @AppStorage(CoverCacheLimit.defaultsKey) private var coverLimit = CoverCacheLimit.standard

    var body: some View {
        StorageSettingsContent(
            storage: downloads.storage,
            usage: usage,
            songLimit: $songLimit,
            coverLimit: $coverLimit,
            clearCache: {
                Task { await clearCache() }
            },
            isOffline: OfflinePages.isOffline(accounts: accounts, downloads: downloads)
        )
        .task(id: accounts.currentAccountId) {
            await downloads.activate(
                accountId: accounts.currentAccountId,
                musicConnection: accounts.currentMusicConnection
            )
            await measure()
            #if DEBUG
            UITestRouteSession.shared.loaded("settings-storage")
            #endif
        }
        .onChange(of: songLimit) {
            Task {
                await SongCache.shared.applyLimit()
                await measure()
            }
        }
        .onChange(of: coverLimit) {
            Task {
                await ArtworkStorage.applyLimit()
                await measure()
            }
        }
    }

    private func measure() async {
        usage = await StorageUsage.measure()
    }

    // Downloads and the playing song stay.
    private func clearCache() async {
        await SongCache.shared.removeAll()
        await ArtworkStorage.removeAll()
        try? await ResponseCache.shared.removeAll()
        LrclibLyrics.shared.forget()
        await measure()
    }
}

/// Bar colors in a fixed order, checked for color-blind separation on the dark Settings surface.
private enum StorageColor {
    static let downloads = SongbirdColor.accentFill
    static let songs = Color(red: 0x19 / 255, green: 0x9E / 255, blue: 0x70 / 255)
    static let covers = Color(red: 0xD9 / 255, green: 0x59 / 255, blue: 0x26 / 255)
    static let library = Color(red: 0x39 / 255, green: 0x87 / 255, blue: 0xE5 / 255)
}

private struct StorageSettingsContent: View {
    let storage: DownloadStorage
    let usage: StorageUsage
    @Binding var songLimit: SongCacheLimit
    @Binding var coverLimit: CoverCacheLimit
    let clearCache: () -> Void
    var isOffline = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                BrowseContentTitle(title: String(localized: "Storage"))
                StorageBarCard(
                    headline: String(
                        localized:
                            "\(bytes(storage.totalBytes + usage.cacheBytes + usage.keptBytes)) on this \(ThisDevice.name)"
                    ),
                    segments: [
                        StorageBarCard.Segment(
                            title: String(localized: "Downloads"), bytes: storage.totalBytes,
                            color: StorageColor.downloads),
                        StorageBarCard.Segment(
                            title: String(localized: "Song cache"), bytes: usage.songBytes, color: StorageColor.songs),
                        StorageBarCard.Segment(
                            title: String(localized: "Covers"), bytes: usage.allCoverBytes, color: StorageColor.covers),
                        StorageBarCard.Segment(
                            title: String(localized: "Library"), bytes: usage.allLibraryBytes,
                            color: StorageColor.library),
                    ],
                    freeBytes: storage.freeBytes, capacityBytes: storage.capacityBytes
                )
                SettingsColumns {
                    SettingsSection(title: ThisDevice.onThis) {
                        NavigationLink {
                            DownloadsSettingsView()
                        } label: {
                            SettingsValueRow(
                                title: String(localized: "Downloads"), value: bytes(storage.totalBytes),
                                showsDisclosure: true
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Downloads")
                        .accessibilityValue(bytes(storage.totalBytes))
                        SettingsDivider()
                        SettingsValueRow(title: String(localized: "Song cache"), value: bytes(usage.songBytes))
                            .accessibilityElement(children: .combine)
                        SettingsDivider()
                        SettingsValueRow(title: String(localized: "Covers"), value: bytes(usage.allCoverBytes))
                            .accessibilityElement(children: .combine)
                        SettingsDivider()
                        SettingsValueRow(title: String(localized: "Library"), value: bytes(usage.allLibraryBytes))
                            .accessibilityElement(children: .combine)
                    }
                } second: {
                    SettingsSection(
                        title: String(localized: "Limits"),
                        footer: String(
                            localized:
                                "Songs you've played stay here so they start faster. The oldest go first."
                        )
                    ) {
                        limitMenu(
                            String(localized: "Song cache"), accessibilityTitle: String(localized: "Song cache limit"),
                            selection: $songLimit, choices: SongCacheLimit.allCases,
                            name: StorageSettingsFormatting.limit
                        )
                        SettingsDivider()
                        limitMenu(
                            String(localized: "Covers"), accessibilityTitle: String(localized: "Covers limit"),
                            selection: $coverLimit, choices: CoverCacheLimit.allCases,
                            name: StorageSettingsFormatting.limit
                        )
                    }
                    SettingsCard {
                        SettingsDestructiveRow(
                            title: String(localized: "Clear Cache"),
                            question: StorageSettingsFormatting.clearTitle(usage.cacheBytes),
                            // Offline, the songs kept from listening are the only ones besides downloads that play.
                            message: isOffline
                                ? String(localized: "Downloads stay. Other songs won't play until you're back online.")
                                : String(localized: "Your downloads stay."),
                            isDisabled: usage.cacheBytes == 0, action: { clearCache() }
                        )
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
            // Measured and cleared sizes count to their new values and the bar slides to match.
            .contentTransition(.numericText())
            .animation(reduceMotion ? nil : SongbirdMotion.large, value: usage)
            .animation(reduceMotion ? nil : SongbirdMotion.large, value: storage.totalBytes)
            .animation(reduceMotion ? nil : SongbirdMotion.large, value: storage.freeBytes)
        }
        .phoneLandscapeReadingWidth()
        .settingsTheme()
        .navigationTitle("Storage")
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
    }

    private func bytes(_ value: Int64) -> String { DownloadsSettingsFormatting.bytes(value) }

    private func limitMenu<Limit: Hashable>(
        _ title: String, accessibilityTitle: String, selection: Binding<Limit>, choices: [Limit],
        name: @escaping (Limit) -> String
    ) -> some View {
        SettingsRowMenu {
            Picker(accessibilityTitle, selection: selection) {
                ForEach(choices, id: \.self) { choice in
                    Text(name(choice)).tag(choice)
                }
            }
        } label: {
            let layout =
                dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 12))
            layout {
                SettingsRowText(text: title)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 4) {
                    Text(name(selection.wrappedValue))
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.white.dimmed(0.35))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(.secondaryText)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(minHeight: 46)
            .contentShape(.rect)
        }
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(name(selection.wrappedValue))
    }
}

@MainActor
private enum StorageSettingsPreview {
    static var storage: DownloadStorage {
        var storage = DownloadStorage()
        storage.accountBytes = 12_400_000_000
        storage.totalBytes = 12_400_000_000
        storage.freeBytes = 86_000_000_000
        storage.capacityBytes = 128_000_000_000
        return storage
    }

    static var content: some View {
        StorageSettingsContent(
            storage: storage,
            usage: StorageUsage(songBytes: 1_200_000_000, coverBytes: 214_000_000, libraryBytes: 4_100_000),
            songLimit: .constant(.gigabytes2),
            coverLimit: .constant(.megabytes300),
            clearCache: {}
        )
    }
}

#Preview("Storage") {
    NavigationStack { StorageSettingsPreview.content }
}

#Preview("Accessible storage") {
    NavigationStack { StorageSettingsPreview.content }
        .environment(\.dynamicTypeSize, .accessibility3)
}

extension StorageUsage {
    /// What the song cache, covers and saved screens take on disk now, and what is kept for offline.
    static func measure() async -> StorageUsage {
        async let songs = SongCache.shared.byteCount()
        async let covers = ArtworkStorage.byteCount()
        async let library = ResponseCache.shared.byteCount()
        async let keptCovers = ArtworkStorage.keptByteCount()
        async let savedPages = SavedPageStore.shared.byteCount()
        return StorageUsage(
            songBytes: await songs, coverBytes: await covers, libraryBytes: await library,
            keptCoverBytes: await keptCovers, savedPageBytes: await savedPages
        )
    }
}
