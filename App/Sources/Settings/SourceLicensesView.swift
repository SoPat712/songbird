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
                            "Songbird is licensed under AGPL-3.0 with an app-store exception. The exception permits app-store distribution when the corresponding source is publicly available and no restrictions are added beyond the store's own."
                    )
                ) {
                    repositoryLink("https://github.com/SoPat712/songbird", label: "Songbird source code on GitHub")
                    SettingsDivider()
                    textLink(
                        title: String(localized: "GNU Affero General Public License"), value: "AGPL-3.0",
                        page: LicenseTextPage(title: "AGPL-3.0", documents: [LicenseDocument("LICENSE", nil)]))
                    SettingsDivider()
                    textLink(
                        title: String(localized: "App-store exception"), value: String(localized: "Section 7"),
                        page: LicenseTextPage(
                            title: String(localized: "App-store exception"),
                            documents: [LicenseDocument("LICENSE-EXCEPTION", "md")]))
                }

                SettingsSection(title: String(localized: "Open source packages")) {
                    ForEach(OpenSourcePackage.all, id: \.self) { package in
                        textLink(
                            title: package.name, value: package.license,
                            page: LicenseTextPage(
                                title: package.name, documents: package.documents, repository: package.repository))
                        if package != OpenSourcePackage.all.last { SettingsDivider() }
                    }
                }

                SettingsSection(title: String(localized: "Pictures")) {
                    textLink(
                        title: String(localized: "Genre pictures"), value: "CC0",
                        page: LicenseTextPage(
                            title: String(localized: "Genre pictures"), documents: [.genrePictures]))
                    SettingsDivider()
                    textLink(
                        title: String(localized: "Welcome pictures"), value: "CC0",
                        page: LicenseTextPage(
                            title: String(localized: "Welcome pictures"), documents: [.welcomePictures]))
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
            .padReadingWidth()
        }
        .phoneLandscapeReadingWidth()
        .settingsTheme()
        .navigationTitle("Source code & licenses")
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
    }

    private func textLink(title: String, value: String, page: LicenseTextPage) -> some View {
        NavigationLink {
            LicenseTextView(page: page)
        } label: {
            SettingsValueRow(title: title, value: value, showsDisclosure: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(value)")
    }
}

/// The row that opens a project's source code on GitHub.
@MainActor @ViewBuilder
private func repositoryLink(_ address: String, label: LocalizedStringKey) -> some View {
    if let url = URL(string: address) {
        Link(destination: url) {
            SettingsValueRow(
                title: String(localized: "Source code"), value: String(localized: "GitHub"), showsDisclosure: true,
                symbol: "chevron.left.forwardslash.chevron.right"
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// What a license page shows: its texts, and where the project's source is when that isn't Songbird itself.
private struct LicenseTextPage {
    let title: String
    let documents: [LicenseDocument]
    var repository: String?
}

private struct LicenseTextView: View {
    let page: LicenseTextPage
    /// Nil until the texts have been read; a text that couldn't be read is left out.
    @State private var texts: [String]?

    var body: some View {
        ScrollView {
            // Lazy, so a long license isn't laid out before it is reached.
            LazyVStack(alignment: .leading, spacing: 18) {
                BrowseContentTitle(title: page.title)
                if let repository = page.repository {
                    SettingsCard {
                        repositoryLink(repository, label: "\(page.title) source code on GitHub")
                    }
                }
                if let texts {
                    ForEach(texts, id: \.self) { text in
                        Text(verbatim: text)
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if texts.count < page.documents.count {
                        Text("Couldn't load this text. You can also read it with the source code on GitHub.")
                            .font(.body)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    LoadingDots()
                        .accessibilityLabel("Loading license text")
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
            .padReadingWidth()
        }
        .phoneLandscapeReadingWidth()
        .settingsTheme()
        .navigationTitle(page.title)
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
        .task {
            let documents = page.documents
            texts = await Task.detached { documents.compactMap { $0.text(in: .main) } }.value
        }
    }
}

#Preview {
    NavigationStack {
        SourceLicensesView()
    }
}
