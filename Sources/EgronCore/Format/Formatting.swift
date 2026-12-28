import Foundation

/// Display formatting shared by every screen. Digits follow the Mac's region; units are decimal and the same everywhere.
public enum Formatting {
    /// Decimal (1000-based) units: "0 B", "88 KB", "2.4 MB".
    public static func bytes(_ value: UInt64, locale: Locale = .current) -> String {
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
        return String(format: "%.\(digits)f", locale: locale, v) + " " + units[i]
    }

    public static func rate(_ bytesPerSecond: Double, locale: Locale = .current) -> String {
        bytes(UInt64(max(0, bytesPerSecond)), locale: locale) + "/s"
    }

    public static func rateParts(_ bytesPerSecond: Double, locale: Locale = .current) -> (value: String, unit: String) {
        let s = rate(bytesPerSecond, locale: locale)
        let parts = s.split(separator: " ", maxSplits: 1).map(String.init)
        return (parts[0], parts.count > 1 ? parts[1] : "")
    }

    public static func count(_ n: Int, locale: Locale = .current) -> String {
        n.formatted(.number.locale(locale))
    }
}

public enum PortServices {
    private static let names: [UInt16: String] = [
        20: "ftp-data", 21: "ftp", 22: "ssh", 23: "telnet", 25: "smtp", 53: "dns", 67: "dhcp", 80: "http", 110: "pop3",
        123: "ntp", 143: "imap", 161: "snmp", 389: "ldap", 443: "https", 465: "smtps", 514: "syslog", 587: "submission",
        631: "ipp", 853: "dns-over-tls", 993: "imaps", 995: "pop3s", 1194: "openvpn", 1883: "mqtt", 3306: "mysql",
        3389: "rdp", 5222: "xmpp", 5353: "mdns", 5432: "postgres", 5900: "vnc", 6379: "redis", 8080: "http-alt",
        8443: "https-alt", 51820: "wireguard",
    ]
    public static func name(for port: UInt16) -> String? { names[port] }
    public static func display(_ port: UInt16) -> String { name(for: port).map { "\(port) (\($0))" } ?? "\(port)" }
}
