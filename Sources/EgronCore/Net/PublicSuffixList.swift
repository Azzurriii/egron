import Foundation
import os

/// The Public Suffix List (publicsuffix.org): the names under which unrelated parties register their own domains
/// ("com", "co.uk", "github.io"). It tells where a host's registrable domain begins, so that "any server in ..."
/// never means a whole registry or a whole hosting provider. Parsed from the list's own text format; both of its
/// sections (ICANN and private) are used.
public struct PublicSuffixList: Sendable {
    private var exact: Set<String> = []
    /// "*.ck" is stored as "ck": every name directly under it is a public suffix.
    private var wildcards: Set<String> = []
    /// "!www.ck": not a suffix although a wildcard says so.
    private var exceptions: Set<String> = []

    /// Number of rules read.
    public var count: Int { exact.count + wildcards.count + exceptions.count }
    public var isEmpty: Bool { count == 0 }

    /// Parses the list's text: one rule per line, `//` comments, rules end at the first whitespace.
    public init(text: String) {
        for line in text.split(whereSeparator: \.isNewline) {
            guard let token = line.split(whereSeparator: \.isWhitespace).first, !token.hasPrefix("//") else { continue }
            var rule = String(token).lowercased()
            let isException = rule.hasPrefix("!"), isWildcard = rule.hasPrefix("*.")
            if isException { rule.removeFirst() } else if isWildcard { rule.removeFirst(2) }
            // Internationalised rules are written in Unicode; hosts arrive in their ASCII ("xn--") form.
            if !rule.utf8.allSatisfy({ $0 < 0x80 }) {
                var components = URLComponents()
                components.host = rule
                guard let ascii = components.encodedHost?.lowercased(), ascii.utf8.allSatisfy({ $0 < 0x80 }) else { continue }
                rule = ascii
            }
            guard !rule.isEmpty, !rule.contains("*") else { continue }
            if isException { exceptions.insert(rule) } else if isWildcard { wildcards.insert(rule) } else { exact.insert(rule) }
        }
    }

    public init(url: URL) throws { self.init(text: try String(contentsOf: url, encoding: .utf8)) }

    /// How many trailing labels of `labels` form the public suffix (at least one: an unlisted top-level name is a
    /// suffix by the list's default rule).
    private func suffixLength(_ labels: [Substring]) -> Int {
        for i in labels.indices {   // longest candidate first
            let candidate = labels[i...].joined(separator: ".")
            if exceptions.contains(candidate) { return labels.count - i - 1 }
            if exact.contains(candidate) { return labels.count - i }
            if i + 1 < labels.count, wildcards.contains(labels[(i + 1)...].joined(separator: ".")) { return labels.count - i }
        }
        return 1
    }

    /// The public suffix plus one label ("a.b.example.co.uk" -> "example.co.uk"). A host that is itself a public
    /// suffix is returned whole. `host` must be a normalised name, not an address.
    public func registrableDomain(of host: String) -> String {
        let labels = host.split(separator: ".")
        guard labels.count > 1 else { return host }
        let take = min(labels.count, suffixLength(labels) + 1)
        return labels.suffix(take).joined(separator: ".")
    }
}

extension DomainName {
    private static let installedList = OSAllocatedUnfairLock<PublicSuffixList?>(initialState: nil)

    /// Makes `baseDomain(of:)` use the Public Suffix List. The app installs the bundled list at launch; without one
    /// the built-in approximation is used alone.
    public static func install(publicSuffixList list: PublicSuffixList?) {
        installedList.withLock { $0 = list.flatMap { $0.isEmpty ? nil : $0 } }
    }

    /// The installed list's answer for a normalised host name, or `nil` when no list is installed.
    static func listedBaseDomain(of host: String) -> String? {
        installedList.withLock { $0?.registrableDomain(of: host) }
    }
}
