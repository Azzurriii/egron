import Foundation
import Testing
@testable import EgronCore

@Suite("Rule schedules") struct RuleScheduleTests {
    static let berlin = TimeZone(identifier: "Europe/Berlin")!
    static let tokyo = TimeZone(identifier: "Asia/Tokyo")!

    /// A wall-clock time in `zone`. 2026-03-23 is a Monday.
    static func at(_ day: Int, month: Int = 3, _ hour: Int, _ minute: Int = 0, in zone: TimeZone = berlin) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        return c.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    @Test func windowInsideOneDay() {
        let s = RuleSchedule(weekdays: RuleSchedule.workdays, start: 9 * 60, end: 17 * 60)
        #expect(s.contains(Self.at(23, 10), in: Self.berlin))
        #expect(s.contains(Self.at(23, 9), in: Self.berlin))
        #expect(!s.contains(Self.at(23, 8, 59), in: Self.berlin))
        #expect(!s.contains(Self.at(23, 17), in: Self.berlin))
        #expect(!s.contains(Self.at(28, 10), in: Self.berlin))   // Saturday
    }

    @Test func windowCrossingMidnightBelongsToTheDayItStarts() {
        let friday = RuleSchedule(weekdays: [6], start: 22 * 60, end: 6 * 60)
        #expect(friday.contains(Self.at(27, 23), in: Self.berlin))
        #expect(friday.contains(Self.at(28, 5, 59), in: Self.berlin))
        #expect(!friday.contains(Self.at(28, 6), in: Self.berlin))
        #expect(!friday.contains(Self.at(28, 23), in: Self.berlin))
        #expect(!friday.contains(Self.at(27, 5), in: Self.berlin))
        #expect(!friday.contains(Self.at(26, 23), in: Self.berlin))
    }

    @Test func equalTimesMeanTwentyFourHours() {
        let saturday = RuleSchedule(weekdays: [7], start: 0, end: 0)
        #expect(saturday.contains(Self.at(28, 0), in: Self.berlin))
        #expect(saturday.contains(Self.at(28, 23, 59), in: Self.berlin))
        #expect(!saturday.contains(Self.at(29, 0), in: Self.berlin))
        #expect(!saturday.contains(Self.at(27, 23, 59), in: Self.berlin))
    }

    @Test func daylightSavingStartKeepsClockTimes() {
        // Berlin skips 2:00 to 3:00 on Sunday 29 March 2026. A window inside the gap begins at 3:00.
        let gap = RuleSchedule(weekdays: [1], start: 2 * 60 + 30, end: 3 * 60 + 30)
        #expect(!gap.contains(Self.at(29, 1, 59), in: Self.berlin))
        #expect(gap.contains(Self.at(29, 3), in: Self.berlin))
        #expect(!gap.contains(Self.at(29, 3, 30), in: Self.berlin))
        // The night window still ends at 6:00 on the clock, one hour sooner in elapsed time.
        let night = RuleSchedule(weekdays: [7], start: 22 * 60, end: 6 * 60)
        #expect(night.contains(Self.at(29, 5, 59), in: Self.berlin))
        #expect(!night.contains(Self.at(29, 6), in: Self.berlin))
    }

    @Test func daylightSavingEndRepeatsTheHour() {
        // Berlin goes from 3:00 back to 2:00 on Sunday 25 October 2026: 2:15 happens twice, and both are inside.
        let s = RuleSchedule(weekdays: [1], start: 2 * 60, end: 2 * 60 + 30)
        let summer = Date(timeIntervalSince1970: 1_792_887_300)   // 2026-10-25 00:15 UTC = 2:15 CEST
        let winter = summer.addingTimeInterval(3600)              // 01:15 UTC = 2:15 CET
        #expect(s.contains(summer, in: Self.berlin))
        #expect(s.contains(winter, in: Self.berlin))
        #expect(!s.contains(winter.addingTimeInterval(20 * 60), in: Self.berlin))
    }

    @Test func timeZoneChangeMovesTheWindowWithTheClock() {
        let s = RuleSchedule(weekdays: RuleSchedule.workdays, start: 9 * 60, end: 17 * 60)
        let instant = Self.at(23, 10)   // 10:00 in Berlin is 18:00 in Tokyo
        #expect(s.contains(instant, in: Self.berlin))
        #expect(!s.contains(instant, in: Self.tokyo))
    }

    @Test func decodingRejectsMalformedSchedules() throws {
        func decode(_ json: String) throws -> RuleSchedule { try JSONDecoder().decode(RuleSchedule.self, from: Data(json.utf8)) }
        #expect(try decode(#"{"weekdays":[2,3],"start":540,"end":1020}"#) == RuleSchedule(weekdays: [2, 3], start: 540, end: 1020))
        #expect(throws: DecodingError.self) { try decode(#"{"weekdays":[],"start":540,"end":1020}"#) }
        #expect(throws: DecodingError.self) { try decode(#"{"weekdays":[8],"start":540,"end":1020}"#) }
        #expect(throws: DecodingError.self) { try decode(#"{"weekdays":[2],"start":-1,"end":1020}"#) }
        #expect(throws: DecodingError.self) { try decode(#"{"weekdays":[2],"start":540,"end":1440}"#) }
    }

    @Test func ruleRoundTripsAndOlderRulesHaveNoSchedule() throws {
        var rule = Fx.rule(.deny, server: .domain("slack.com"))
        rule.schedule = RuleSchedule(weekdays: [7, 1], start: 0, end: 0)
        let data = try JSONEncoder().encode(rule)
        #expect(String(decoding: data, as: UTF8.self).contains(#""weekdays":[1,7]"#))
        #expect(try JSONDecoder().decode(Rule.self, from: data).schedule == rule.schedule)
        let old = try JSONEncoder().encode(Fx.rule(.deny))
        #expect(try JSONDecoder().decode(Rule.self, from: old).schedule == nil)
    }

    @Test func importRejectsAnInvalidSchedule() throws {
        var rule = Fx.rule(.deny)
        rule.schedule = RuleSchedule(weekdays: [], start: 0, end: 60)
        #expect(!RuleValidator.validate(rule).isEmpty)
        let data = try RulesArchive(groups: [Fx.group], rules: [rule]).encoded()
        #expect(throws: RulesArchive.ImportError.self) { try RulesArchive.decode(data) }
    }

    @Test func fingerprintIncludesTheSchedule() {
        var rule = Fx.rule(.deny)
        let before = RuleEngine.Configuration(rules: [rule], groups: [Fx.group]).fingerprint
        rule.schedule = RuleSchedule(weekdays: [2], start: 0, end: 60)
        #expect(RuleEngine.Configuration(rules: [rule], groups: [Fx.group]).fingerprint != before)
    }

    @Test func scheduledRuleCoversOnlyTheSameSchedule() {
        let window = RuleSchedule(weekdays: [2], start: 0, end: 60)
        var broad = Fx.rule(.deny)
        broad.schedule = window
        let narrow = Fx.rule(.deny, server: .domain("slack.com"))
        #expect(!RuleAnalyzer.covers(broad, narrow))
        var scheduledNarrow = narrow
        scheduledNarrow.schedule = window
        #expect(RuleAnalyzer.covers(broad, scheduledNarrow))
        #expect(RuleAnalyzer.covers(Fx.rule(.deny), scheduledNarrow))
    }
}
