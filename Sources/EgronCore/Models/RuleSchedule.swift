import Foundation

/// When a rule applies: on chosen days of the week, between two wall-clock times in the Mac's time zone.
///
/// A window whose end is not after its start crosses midnight and belongs to the day it starts on: Friday 22:00 to
/// 6:00 runs from Friday 22:00 to Saturday 6:00. Equal start and end mean 24 hours from the start (0:00 to 0:00 is
/// the whole day). Times are compared as wall-clock hours and minutes, so a window keeps its clock times across
/// daylight saving changes and time zone moves.
public struct RuleSchedule: Sendable, Hashable, Codable {
    /// Days the window starts on, `Calendar` numbering: 1 is Sunday, 7 is Saturday.
    public var weekdays: Set<Int>
    /// Minutes after midnight, 0 to 1439.
    public var start: Int
    public var end: Int

    public static let minutesPerDay = 1440
    public static let weekdayNumbers = 1...7
    public static let workdays: Set<Int> = [2, 3, 4, 5, 6]
    public static let weekend: Set<Int> = [1, 7]

    public init(weekdays: Set<Int>, start: Int, end: Int) {
        self.weekdays = weekdays; self.start = start; self.end = end
    }

    /// Problems that make a schedule unusable. Empty means valid.
    public var issues: [String] {
        var out: [String] = []
        if weekdays.isEmpty { out.append("the schedule has no days") }
        if !weekdays.isSubset(of: Set(Self.weekdayNumbers)) { out.append("the schedule names a day that does not exist") }
        if !(0..<Self.minutesPerDay).contains(start) || !(0..<Self.minutesPerDay).contains(end) {
            out.append("the schedule has a time outside the day")
        }
        return out
    }

    var crossesMidnight: Bool { end <= start }

    /// Whether `date` falls inside the window, read as wall-clock time in `timeZone`.
    public func contains(_ date: Date, in timeZone: TimeZone) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        guard let weekday = parts.weekday, let hour = parts.hour, let minute = parts.minute else { return false }
        let now = hour * 60 + minute
        if !crossesMidnight { return weekdays.contains(weekday) && start <= now && now < end }
        let yesterday = weekday == 1 ? 7 : weekday - 1
        return (weekdays.contains(weekday) && now >= start) || (weekdays.contains(yesterday) && now < end)
    }

    // MARK: - Coding

    private enum CodingKeys: String, CodingKey { case weekdays, start, end }

    /// Rejects what `issues` reports: a schedule arrives from the app over XPC and from imported files.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(weekdays: Set(try c.decode([Int].self, forKey: .weekdays)), start: try c.decode(Int.self, forKey: .start),
                  end: try c.decode(Int.self, forKey: .end))
        if let issue = issues.first {
            throw DecodingError.dataCorruptedError(forKey: .weekdays, in: c, debugDescription: issue)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(weekdays.sorted(), forKey: .weekdays)
        try c.encode(start, forKey: .start)
        try c.encode(end, forKey: .end)
    }
}
