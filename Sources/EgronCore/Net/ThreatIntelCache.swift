import Foundation
import CryptoKit

/// The `X-RateLimit-*` and `Retry-After` headers of a provider's answer.
public struct ThreatIntelRateLimit: Sendable, Codable, Equatable {
    public var limit: Int?
    public var remaining: Int?
    public var reset: Date?
    public var retryAfter: TimeInterval?

    public init(limit: Int? = nil, remaining: Int? = nil, reset: Date? = nil, retryAfter: TimeInterval? = nil) {
        self.limit = limit; self.remaining = remaining; self.reset = reset; self.retryAfter = retryAfter
    }

    init?(_ response: URLResponse) {
        guard let http = response as? HTTPURLResponse else { return nil }
        let number = { (name: String) in http.value(forHTTPHeaderField: name).flatMap(Int.init) }
        self.init(limit: number("X-RateLimit-Limit"), remaining: number("X-RateLimit-Remaining"),
                  reset: number("X-RateLimit-Reset").map { Date(timeIntervalSince1970: TimeInterval($0)) },
                  retryAfter: number("Retry-After").map(TimeInterval.init))
        if limit == nil, remaining == nil, reset == nil, retryAfter == nil { return nil }
    }
}

/// Verdicts and the day's request count, kept across launches so an address is not asked about twice and the
/// daily quota is not overrun. Pure bookkeeping, no I/O. Days are UTC.
public struct ThreatIntelCache: Sendable, Codable, Equatable {
    public struct Usage: Sendable, Codable, Equatable {
        public var day: Int
        public var used: Int
        /// The provider said the quota is spent; nothing is sent before this.
        public var blockedUntil: Date?
        var keyDigest: String
    }

    static let retention: TimeInterval = 30 * 86_400
    static let capacity = 5_000

    public private(set) var verdicts: [String: ThreatIntelVerdict] = [:]
    public private(set) var usage: [String: Usage] = [:]

    public init() {}

    public static func day(_ date: Date) -> Int { Int((date.timeIntervalSince1970 / 86_400).rounded(.down)) }

    /// Requests sent today with this key.
    public func used(_ provider: ThreatIntelProvider, apiKey: String, now: Date) -> Int {
        current(provider, apiKey: apiKey, now: now).used
    }

    /// Whether one more request fits under `dailyLimit` (nil for a provider without one).
    public func canSend(_ provider: ThreatIntelProvider, apiKey: String, dailyLimit: Int?, now: Date) -> Bool {
        let today = current(provider, apiKey: apiKey, now: now)
        if let until = today.blockedUntil, now < until { return false }
        return dailyLimit.map { today.used < $0 } ?? true
    }

    /// Counts a request. Call before sending it: a request that fails still costs quota.
    public mutating func spend(_ provider: ThreatIntelProvider, apiKey: String, now: Date) {
        var today = current(provider, apiKey: apiKey, now: now)
        today.used += 1
        usage[provider.rawValue] = today
    }

    public mutating func record(_ verdict: ThreatIntelVerdict, apiKey: String, now: Date) {
        var today = current(verdict.provider, apiKey: apiKey, now: now)
        let rate = verdict.rateLimit
        // The provider's own count includes requests made elsewhere with the same key.
        if let limit = rate?.limit, let remaining = rate?.remaining { today.used = max(today.used, limit - remaining) }
        if verdict.failure == .rateLimited || rate?.remaining == 0 {
            let tomorrow = Date(timeIntervalSince1970: TimeInterval(Self.day(now) + 1) * 86_400)
            today.blockedUntil = rate?.reset ?? rate?.retryAfter.map { now.addingTimeInterval($0) } ?? tomorrow
        }
        usage[verdict.provider.rawValue] = today
        if verdict.status != .error {
            var kept = verdict
            kept.rateLimit = nil
            verdicts[verdict.ip] = kept
        }
        prune(now: now)
    }

    public mutating func forgetVerdicts() { verdicts = [:] }

    mutating func prune(now: Date) {
        verdicts = verdicts.filter { now.timeIntervalSince($0.value.checkedAt) < Self.retention }
        guard verdicts.count > Self.capacity else { return }
        let newest = verdicts.sorted { $0.value.checkedAt > $1.value.checkedAt }.prefix(Self.capacity)
        verdicts = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
    }

    /// Today's entry. A new day starts from zero; so does another key, which has its own quota. A block that
    /// reaches past midnight stays.
    private func current(_ provider: ThreatIntelProvider, apiKey: String, now: Date) -> Usage {
        let digest = SHA256.hash(data: Data(apiKey.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let today = Self.day(now)
        guard let saved = usage[provider.rawValue], saved.keyDigest == digest else {
            return Usage(day: today, used: 0, keyDigest: digest)
        }
        if saved.day == today { return saved }
        return Usage(day: today, used: 0, blockedUntil: saved.blockedUntil.flatMap { $0 > now ? $0 : nil }, keyDigest: digest)
    }
}
