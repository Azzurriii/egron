import Foundation

/// Display formatting shared by every screen. All functions are pure and locale-independent
/// (the design uses decimal SI units and a "." decimal separator).
public enum Formatting {
    /// "0 B", "88 KB", "2.4 MB", "46.0 MB", "128 MB", "1.92 GB". Decimal (1000-based) units.
    public static func bytes(_ value: UInt64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var v = Double(value)
        var i = 0
        while v >= 1000, i < units.count - 1 { v /= 1000; i += 1 }
        let digits: Int
        switch i {
        case 0, 1: digits = 0
        case 2: digits = v < 100 ? 1 : 0
        default: digits = v < 10 ? 2 : (v < 100 ? 1 : 0)
        }
        return String(format: "%.\(digits)f", v) + " " + units[i]
    }

    /// "184 KB/s", "2.4 MB/s"
    public static func rate(_ bytesPerSecond: Double) -> String {
        bytes(UInt64(max(0, bytesPerSecond))) + "/s"
    }

    /// Splits a rate into number and unit for stat tiles: ("2.4", "MB/s").
    public static func rateParts(_ bytesPerSecond: Double) -> (value: String, unit: String) {
        let s = rate(bytesPerSecond)
        let parts = s.split(separator: " ", maxSplits: 1).map(String.init)
        return (parts[0], parts.count > 1 ? parts[1] : "")
    }

    /// "now", "2 min", "3 h", "94 d". `nil` renders as "Never".
    public static func relativeTime(from date: Date?, to now: Date = Date(), nowLabel: String = "now") -> String {
        guard let date else { return "Never" }
        let s = max(0, now.timeIntervalSince(date))
        switch s {
        case ..<60: return nowLabel
        case ..<3600: return "\(Int(s / 60)) min"
        case ..<86_400: return "\(Int(s / 3600)) h"
        default: return "\(Int(s / 86_400)) d"
        }
    }

    /// "1,204", "48,112" (always "," grouping).
    public static func count(_ n: Int) -> String {
        let digits = String(abs(n))
        var out = ""
        for (i, ch) in digits.reversed().enumerated() {
            if i > 0, i % 3 == 0 { out.append(",") }
            out.append(ch)
        }
        return (n < 0 ? "-" : "") + String(out.reversed())
    }

    /// "12 Oct" (same year) or "12 Oct 2025". `nil` renders as "Unknown".
    public static func shortDate(_ date: Date?, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date else { return "Unknown" }
        let f = DateFormatter()
        f.calendar = calendar
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = calendar.isDate(date, equalTo: now, toGranularity: .year) ? "d MMM" : "d MMM yyyy"
        f.timeZone = calendar.timeZone
        return f.string(from: date)
    }
}

/// Well-known port numbers.
public enum PortServices {
    private static let names: [UInt16: String] = [
        20: "ftp-data", 21: "ftp", 22: "ssh", 23: "telnet", 25: "smtp", 53: "dns", 67: "dhcp", 80: "http", 110: "pop3",
        123: "ntp", 143: "imap", 161: "snmp", 389: "ldap", 443: "https", 465: "smtps", 514: "syslog", 587: "submission",
        631: "ipp", 853: "dns-over-tls", 993: "imaps", 995: "pop3s", 1194: "openvpn", 1883: "mqtt", 3306: "mysql",
        3389: "rdp", 5222: "xmpp", 5353: "mdns", 5432: "postgres", 5900: "vnc", 6379: "redis", 8080: "http-alt",
        8443: "https-alt", 51820: "wireguard",
    ]
    /// "https" for 443, `nil` if unknown.
    public static func name(for port: UInt16) -> String? { names[port] }
    /// "443 (https)" or "8801".
    public static func display(_ port: UInt16) -> String { name(for: port).map { "\(port) (\($0))" } ?? "\(port)" }
}
