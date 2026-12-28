import Foundation
import Testing

/// Reads the app's string catalogs from the repository and checks every language against the English.
@Suite("String catalog") struct StringCatalogTests {
    private struct Catalog: Decodable {
        struct Unit: Decodable { var state: String; var value: String }
        struct Variations: Decodable { var plural: [String: Variation]? }
        struct Variation: Decodable { var stringUnit: Unit }
        struct Localization: Decodable { var stringUnit: Unit?; var variations: Variations? }
        struct Entry: Decodable { var extractionState: String?; var localizations: [String: Localization]? }
        var strings: [String: Entry]
    }

    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private static func catalog(_ name: String) throws -> Catalog {
        try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: root.appendingPathComponent("Resources/\(name).xcstrings")))
    }

    /// The project's languages without English, which is the source.
    private static func languages() throws -> Set<String> {
        let project = try String(contentsOf: root.appendingPathComponent("App/Egron.xcodeproj/project.pbxproj"), encoding: .utf8)
        let list = try #require(project.firstMatch(of: /knownRegions = \(([^)]*)\)/)).1
        return Set(list.split(separator: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\" \t\n")) }).subtracting(["en", "Base", ""])
    }

    /// The forms each language needs. "many" in Spanish, French, Italian and Portuguese is only for millions and falls back to "other".
    private static func pluralForms(_ language: String) -> Set<String> {
        switch language {
        case "ru": ["one", "few", "many", "other"]
        case "ja", "ko", "vi", "zh-Hans", "zh-Hant": ["other"]
        default: ["one", "other"]
        }
    }

    /// The placeholders of a string by position: "%2$@ of %1$lld" is [1: "lld", 2: "@"].
    private static func placeholders(_ text: String) -> [Int: String] {
        var found: [Int: String] = [:]
        for match in text.matches(of: /%(?:(\d+)\$)?(@|lld)/) {
            found[match.1.flatMap { Int($0) } ?? found.count + 1] = String(match.2)
        }
        return found
    }

    @Test(arguments: ["Localizable", "InfoPlist"]) func everyLanguageIsComplete(name: String) throws {
        let languages = try Self.languages()
        // Em dash, en dash, middle dot, bullet and the Japanese middle dot.
        let banned = CharacterSet(charactersIn: "\u{2014}\u{2013}\u{B7}\u{2022}\u{30FB}")
        for (key, entry) in try Self.catalog(name).strings {
            #expect(entry.extractionState != "stale", "No longer used: \(key)")
            let localizations = entry.localizations ?? [:]
            #expect(Set(localizations.keys).subtracting(["en"]) == languages, "Languages of: \(key)")
            let english = localizations["en"]
            let source = english?.stringUnit?.value ?? key
            #expect(source.rangeOfCharacter(from: banned) == nil, "\(source)")
            for (language, localization) in localizations {
                var texts = [localization.stringUnit].compactMap { $0 }
                if let plural = localization.variations?.plural {
                    #expect(Set(plural.keys) == Self.pluralForms(language), "\(language) plural forms: \(key)")
                    texts += plural.values.map(\.stringUnit)
                }
                #expect(!texts.isEmpty && (localization.variations == nil) == (english?.variations == nil), "\(language): \(key)")
                for text in texts {
                    #expect(language == "en" || text.state == "translated", "\(language) is not translated: \(key)")
                    #expect(Self.placeholders(text.value) == Self.placeholders(source), "\(language) placeholders: \(text.value)")
                    #expect(text.value.rangeOfCharacter(from: banned) == nil, "\(language): \(text.value)")
                }
            }
        }
    }
}
