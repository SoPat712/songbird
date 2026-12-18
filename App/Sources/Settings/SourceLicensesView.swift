import DesignSystem
import Foundation
import SwiftUI

struct SourceLicensesView: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                BrowseContentTitle(title: String(localized: "Source code & licenses"))
                SettingsSection(
                    title: String(localized: "Songbird"),
                    footer: String(
                        localized:
                            "Songbird is licensed under AGPL-3.0 with an app-store exception. The exception permits app-store distribution when the corresponding source is publicly available and no restrictions are added beyond the store’s own."
                    )
                ) {
                    Link(destination: URL(string: "https://github.com/SoPat712/songbird")!) {
                        SettingsValueRow(
                            title: String(localized: "Source code"),
                            value: String(localized: "GitHub"),
                            showsDisclosure: true,
                            symbol: "chevron.left.forwardslash.chevron.right"
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Songbird source code on GitHub")

                    SettingsDivider()

                    documentLink(.license)

                    SettingsDivider()

                    documentLink(.appStoreException)
                }

                SettingsSection(title: String(localized: "Open source packages")) {
                    packageLink(
                        name: "GRDB.swift",
                        license: "MIT",
                        repository: "https://github.com/groue/GRDB.swift"
                    )
                    SettingsDivider()
                    packageLink(
                        name: "swift-openapi-runtime",
                        license: "Apache-2.0",
                        repository: "https://github.com/apple/swift-openapi-runtime"
                    )
                    SettingsDivider()
                    packageLink(
                        name: "swift-openapi-urlsession",
                        license: "Apache-2.0",
                        repository: "https://github.com/apple/swift-openapi-urlsession"
                    )
                    SettingsDivider()
                    packageLink(
                        name: "swift-http-types",
                        license: "Apache-2.0",
                        repository: "https://github.com/apple/swift-http-types"
                    )
                    SettingsDivider()
                    packageLink(
                        name: "swift-collections",
                        license: "Apache-2.0",
                        repository: "https://github.com/apple/swift-collections"
                    )
                    SettingsDivider()
                    // The placeholder app icon is Phosphor's "bird" (fill), until the app's own icon replaces it.
                    packageLink(
                        name: "Phosphor Icons",
                        license: "MIT",
                        repository: "https://github.com/phosphor-icons/core"
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
        }
        .phoneLandscapeReadingWidth()
        .settingsTheme()
        .navigationTitle("Source code & licenses")
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
    }

    private func documentLink(_ document: SongbirdLicenseDocument) -> some View {
        NavigationLink {
            SongbirdLicenseDocumentView(document: document)
        } label: {
            SettingsValueRow(
                title: document.title,
                value: document.shortName,
                showsDisclosure: true
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Read \(document.title)")
    }

    private func packageLink(name: String, license: String, repository: String) -> some View {
        Link(destination: URL(string: repository)!) {
            SettingsValueRow(title: name, value: license, showsDisclosure: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name), \(license) license")
        .accessibilityHint("Opens the package’s source code repository.")
    }
}

private enum SongbirdLicenseDocument: Sendable {
    case license
    case appStoreException

    var title: String {
        switch self {
        case .license: String(localized: "GNU Affero General Public License")
        case .appStoreException: String(localized: "App-store exception")
        }
    }

    var shortName: String {
        switch self {
        case .license: "AGPL-3.0"
        case .appStoreException: String(localized: "Section 7")
        }
    }

    private var resourceName: String {
        switch self {
        case .license: "LICENSE"
        case .appStoreException: "LICENSE-EXCEPTION"
        }
    }

    private var resourceExtension: String? {
        switch self {
        case .license: nil
        case .appStoreException: "md"
        }
    }

    func text(in bundle: Bundle = .main) async -> String? {
        await Task.detached { () -> String? in
            let directories: [String?] = ["Licenses", "Resources/Licenses", nil]
            for directory in directories {
                guard
                    let url = bundle.url(
                        forResource: resourceName,
                        withExtension: resourceExtension,
                        subdirectory: directory
                    ), let text = try? String(contentsOf: url, encoding: .utf8)
                else {
                    continue
                }
                return text
            }
            return nil
        }.value
    }
}

private struct SongbirdLicenseDocumentView: View {
    let document: SongbirdLicenseDocument
    @State private var documentText: String?
    @State private var isLoading = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                BrowseContentTitle(title: document.shortName)
                    .padding(.horizontal, 16)
                if isLoading {
                    LoadingDots()
                        .padding(16)
                        .accessibilityLabel("Loading license text")
                } else if let documentText {
                    Text(verbatim: documentText)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                } else {
                    Text(
                        "This license text could not be loaded. You can also read it in Songbird’s source code repository."
                    )
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                }
            }
        }
        .phoneLandscapeReadingWidth()
        .settingsTheme()
        .navigationTitle(document.shortName)
        .hiddenNavigationTitle()
        .task {
            documentText = await document.text()
            isLoading = false
        }
    }
}

#Preview {
    NavigationStack {
        SourceLicensesView()
    }
}
