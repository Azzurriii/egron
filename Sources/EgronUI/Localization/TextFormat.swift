import Foundation
import EgronCore

nonisolated extension Sequence where Element == String {
    /// "3 apps, 12 connections": short facts side by side, with the separator of the app's language.
    var commaJoined: String {
        joined(separator: String(localized: "List.Separator", defaultValue: ", ", comment: "Separates short facts in a line, such as “3 apps, 12 connections”."))
    }

    /// "Safari, Mail": names of the same kind. Chinese and Japanese separate these with a mark of their own.
    var namesJoined: String {
        joined(separator: String(localized: "Names.Separator", defaultValue: ", ", comment: "Separates names in a list, such as “Safari, Mail” or “Mon, Tue”."))
    }

    /// Whole sentences one after the other.
    var sentenceJoined: String {
        joined(separator: String(localized: "Sentence.Separator", defaultValue: " ", comment: "Goes between two sentences. Empty in languages that put no space there."))
    }
}

/// Country names in the app's language, looked up once: tables ask for one per connection.
nonisolated enum CountryNames {
    static let byCode: [String: String] = {
        var names = [GeoLocation.local.countryCode: CommonText.localNetwork]
        for region in Locale.Region.isoRegions {
            names[region.identifier] = Locale.current.localizedString(forRegionCode: region.identifier)
        }
        return names
    }()

    static func name(_ code: String) -> String { byCode[code] ?? code }

    /// The names of `codes` in alphabetical order.
    static func names(_ codes: Set<String>) -> [String] {
        codes.map(name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

/// Words that tables repeat for every row, looked up once.
nonisolated enum CommonText {
    static let unknown = String(localized: "Unknown")
    static let localNetwork = String(localized: "Local network")
    static let multiple = String(localized: "Multiple", comment: "Connections in a group use more than one network or interface.")
}

nonisolated enum TimeText {
    /// "now", "2 min", "3 h", "94 d". `nil` is "Never".
    static func since(_ date: Date?, to now: Date = Date()) -> String {
        guard let date else { return String(localized: "Never") }
        switch age(date, now) {
        case .now: return String(localized: "now", comment: "How long ago something happened: less than a minute.")
        case .minutes(let n): return String(localized: "\(n) min", comment: "How long ago something happened, abbreviated.")
        case .hours(let n): return String(localized: "\(n) h", comment: "How long ago something happened, abbreviated.")
        case .days(let n): return String(localized: "\(n) d", comment: "How long ago something happened, abbreviated.")
        }
    }

    /// "just now", "2 min ago", "3 h ago". `nil` is "Never".
    static func ago(_ date: Date?, to now: Date = Date()) -> String {
        guard let date else { return String(localized: "Never") }
        switch age(date, now) {
        case .now: return String(localized: "just now")
        case .minutes(let n): return String(localized: "\(n) min ago")
        case .hours(let n): return String(localized: "\(n) h ago")
        case .days(let n): return String(localized: "\(n) d ago")
        }
    }

    enum Age { case now, minutes(Int), hours(Int), days(Int) }

    static func age(_ date: Date, _ now: Date) -> Age {
        let s = max(0, now.timeIntervalSince(date))
        return switch s {
        case ..<60: .now
        case ..<3600: .minutes(Int(s / 60))
        case ..<86_400: .hours(Int(s / 3600))
        default: .days(Int(s / 86_400))
        }
    }

    /// "12 Oct" in the current year, "12 Oct 2025" in another, ordered as the Mac's region writes dates. `nil` is "Unknown".
    static func shortDate(_ date: Date?, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        guard let date else { return CommonText.unknown }
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).day().month(.abbreviated)
        return date.formatted(calendar.isDate(date, equalTo: now, toGranularity: .year) ? style : style.year())
    }

    /// "For 5 Minutes", "For 1 Hour": a choice in a menu.
    static func durationTitle(_ seconds: TimeInterval) -> String {
        switch unit(seconds) {
        case .minutes(let n): String(localized: "For \(n) Minutes", comment: "A choice in a menu: how long an answer or a rule lasts.")
        case .hours(let n): String(localized: "For \(n) Hours", comment: "A choice in a menu: how long an answer or a rule lasts.")
        case .days(let n): String(localized: "For \(n) Days", comment: "A choice in a menu: how long an answer or a rule lasts.")
        case .weeks(let n): String(localized: "For \(n) Weeks", comment: "A choice in a menu: how long an answer or a rule lasts.")
        }
    }

    /// "for 5 minutes", "for 1 hour": the end of a sentence about a rule.
    static func durationPhrase(_ seconds: TimeInterval) -> String {
        switch unit(seconds) {
        case .minutes(let n): String(localized: "for \(n) minutes", comment: "Ends a sentence: “Allow Safari to connect to any server, for 5 minutes.”")
        case .hours(let n): String(localized: "for \(n) hours", comment: "Ends a sentence: “Allow Safari to connect to any server, for 2 hours.”")
        case .days(let n): String(localized: "for \(n) days", comment: "Ends a sentence: “Allow Safari to connect to any server, for 2 days.”")
        case .weeks(let n): String(localized: "for \(n) weeks", comment: "Ends a sentence: “Allow Safari to connect to any server, for 2 weeks.”")
        }
    }

    private enum Unit { case minutes(Int), hours(Int), days(Int), weeks(Int) }

    private static func unit(_ seconds: TimeInterval) -> Unit {
        let minutes = Int(seconds / 60)
        return switch minutes {
        case ..<60: .minutes(minutes)
        case ..<1440: .hours(minutes / 60)
        case ..<10_080: .days(minutes / 1440)
        default: .weeks(minutes / 10_080)
        }
    }
}
