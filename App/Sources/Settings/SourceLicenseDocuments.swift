import Foundation

/// A license text shipped in the app, by its file name in Resources/Licenses.
struct LicenseDocument: Hashable, Sendable {
    let resourceName: String
    let resourceExtension: String?

    init(_ resourceName: String, _ resourceExtension: String? = "txt") {
        self.resourceName = resourceName
        self.resourceExtension = resourceExtension
    }

    var fileName: String { resourceExtension.map { "\(resourceName).\($0)" } ?? resourceName }

    func text(in bundle: Bundle) -> String? {
        let directories: [String?] = ["Licenses", "Resources/Licenses", nil]
        for directory in directories {
            if let url = bundle.url(
                forResource: resourceName, withExtension: resourceExtension, subdirectory: directory),
                let text = try? String(contentsOf: url, encoding: .utf8)
            {
                return text
            }
        }
        return nil
    }
}

extension LicenseDocument {
    /// Which museum objects the genre tiles show. Their photographs are free of any conditions; the museums are named all
    /// the same.
    static let genrePictures = LicenseDocument("Genre-Pictures")
    /// The prints on the setup's first page, free of any conditions as well.
    static let welcomePictures = LicenseDocument("Welcome-Pictures")
}

/// A project whose code or artwork is in the app, with the texts its license asks every copy to carry.
struct OpenSourcePackage: Hashable, Sendable {
    let name: String
    let license: String
    let repository: String
    /// The license, then the notice where the project has one, exactly as the version in use ships them.
    let documents: [LicenseDocument]

    static let all = [
        OpenSourcePackage(
            name: "GRDB.swift", license: "MIT", repository: "https://github.com/groue/GRDB.swift",
            documents: [LicenseDocument("GRDB-LICENSE")]),
        OpenSourcePackage(
            name: "SwiftSonic", license: "MIT", repository: "https://github.com/MathieuDubart/SwiftSonic",
            documents: [LicenseDocument("SwiftSonic-LICENSE")]),
        OpenSourcePackage(
            name: "swift-openapi-runtime", license: "Apache-2.0",
            repository: "https://github.com/apple/swift-openapi-runtime",
            documents: [
                LicenseDocument("swift-openapi-runtime-LICENSE"), LicenseDocument("swift-openapi-runtime-NOTICE"),
            ]),
        OpenSourcePackage(
            name: "swift-openapi-urlsession", license: "Apache-2.0",
            repository: "https://github.com/apple/swift-openapi-urlsession",
            documents: [
                LicenseDocument("swift-openapi-urlsession-LICENSE"),
                LicenseDocument("swift-openapi-urlsession-NOTICE"),
            ]),
        OpenSourcePackage(
            name: "swift-http-types", license: "Apache-2.0", repository: "https://github.com/apple/swift-http-types",
            documents: [LicenseDocument("swift-http-types-LICENSE"), LicenseDocument("swift-http-types-NOTICE")]),
        OpenSourcePackage(
            name: "swift-collections", license: "Apache-2.0",
            repository: "https://github.com/apple/swift-collections",
            documents: [LicenseDocument("swift-collections-LICENSE")]),
        // The revocation list that casting checks devices against.
        OpenSourcePackage(
            name: "Chromium", license: "BSD-3-Clause",
            repository: "https://github.com/chromium/chromium",
            documents: [LicenseDocument("Chromium-LICENSE")]),
        // The app icon is its "bird" (fill), until the app's own icon replaces it.
        OpenSourcePackage(
            name: "Phosphor Icons", license: "MIT", repository: "https://github.com/phosphor-icons/core",
            documents: [LicenseDocument("Phosphor-Icons-LICENSE")]),
    ]
}
