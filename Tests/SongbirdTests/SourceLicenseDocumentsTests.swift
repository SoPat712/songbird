import Foundation
import Testing

/// The license texts the app has to carry are files beside the code, so a renamed or forgotten one shows here and
/// not as an error on the page.
struct SourceLicenseDocumentsTests {
    private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    private func bundled(_ name: String) throws -> String {
        try String(contentsOf: root.appending(path: "App/Resources/Licenses/\(name)"), encoding: .utf8)
    }

    @Test(arguments: OpenSourcePackage.all)
    func everyPackageCarriesItsLicenseText(package: OpenSourcePackage) throws {
        let license = try bundled(#require(package.documents.first).fileName)
        let opening =
            switch package.license {
            case "MIT": "Permission is hereby granted"
            case "BSD-3-Clause": "Redistribution and use in source and binary forms"
            default: "Apache License"
            }
        #expect(license.contains(opening))
        #expect(package.license != "MIT" || license.contains("Copyright"))
        for document in package.documents { #expect(try !bundled(document.fileName).isEmpty) }
    }

    /// Every instrument on a genre tile comes from a museum object listed on the page.
    @Test func everyGenrePictureIsListed() throws {
        let pictures = root.appending(path: "App/Resources/Assets.xcassets/Instruments")
        let count = try FileManager.default.contentsOfDirectory(atPath: pictures.path)
            .filter { $0.hasSuffix(".imageset") }.count
        let list = try bundled(LicenseDocument.genrePictures.fileName)
        let objects = list.split(separator: "\n").filter {
            $0.contains("/object/") || $0.contains("/collection/search/")
        }
        #expect(objects.count == count)
        #expect(list.contains("creativecommons.org/publicdomain/zero"))
    }

    /// So does every print on the setup's first page.
    @Test func everyWelcomePictureIsListed() throws {
        let pictures = root.appending(path: "App/Resources/Assets.xcassets/Prints")
        let count = try FileManager.default.contentsOfDirectory(atPath: pictures.path)
            .filter { $0.hasSuffix(".imageset") }.count
        let list = try bundled(LicenseDocument.welcomePictures.fileName)
        #expect(count > 0)
        #expect(list.split(separator: "\n").filter { $0.contains("clevelandart.org/art/") }.count == count)
        #expect(list.contains("creativecommons.org/publicdomain/zero"))
    }

    @Test func copiesMatchTheirOriginals() throws {
        let originals = [
            "SwiftSonic-LICENSE.txt": "Modules/SubsonicAPI/LICENSE", "LICENSE": "LICENSE",
            "LICENSE-EXCEPTION.md": "LICENSE-EXCEPTION.md",
        ]
        for (copy, original) in originals {
            let text = try String(contentsOf: root.appending(path: original), encoding: .utf8)
            #expect(try bundled(copy) == text, "\(copy) differs from \(original)")
        }
    }

    /// A source file taken from Chromium asks for its license beside the code too.
    @Test func chromiumsLicenseIsTheOneBesideTheCode() throws {
        let notices = try String(
            contentsOf: root.appending(path: "Modules/CastKit/THIRD-PARTY-NOTICES.md"), encoding: .utf8)
        #expect(try notices.contains(bundled("Chromium-LICENSE.txt")))
    }

    /// A package added to the project has to be added to the list too.
    @Test func everyResolvedPackageIsListed() throws {
        struct Resolved: Decodable {
            struct Pin: Decodable { let identity: String }
            let pins: [Pin]
        }
        let data = try Data(contentsOf: root.appending(path: "Tuist/Package.resolved"))
        let listed = Set(OpenSourcePackage.all.map { $0.name.lowercased() })
        for pin in try JSONDecoder().decode(Resolved.self, from: data).pins {
            #expect(listed.contains(pin.identity.lowercased()), "\(pin.identity) is missing from the licenses page")
        }
    }
}
