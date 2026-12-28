import Foundation

/// A parsed connection search. Parsing once produces all terms, including precompiled CIDRs.
///
/// Terms are combined with AND. A leading minus negates a term. A term with an unknown field stays
/// ordinary text, including its `unknown:value` spelling.
public struct ConnectionQuery: Sendable, Equatable {
    public enum Field: String, Sendable, CaseIterable {
        case app, host, ip, port, proto, country, city, verdict, rule, list, dir
    }

    public struct Term: Sendable, Hashable {
        public var field: Field?
        public var value: String
        public var isNegated: Bool
        let foldedValue: String
        let hostDots: Int
        let cidr: CIDR?

        public init(field: Field?, value: String, isNegated: Bool = false) {
            self.field = field
            self.value = value
            self.isNegated = isNegated
            self.foldedValue = field == .host ? DomainName.normalize(value) : value.lowercased()
            self.hostDots = field == .host ? foldedValue.utf8.count(where: { $0 == 46 }) : 0
            self.cidr = field == .ip ? CIDR(value) : nil
        }

        public static func == (a: Term, b: Term) -> Bool {
            a.field == b.field && a.value == b.value && a.isNegated == b.isNegated
        }

        public func hash(into hasher: inout Hasher) {
            hasher.combine(field); hasher.combine(value); hasher.combine(isNegated)
        }

        /// The term as it is typed, quoting a value with spaces or quotes so it parses back to the same term.
        public var text: String {
            let quoted = Self.quoted(value)
            let body = field.map { "\($0.rawValue):\(quoted)" } ?? quoted
            return isNegated ? "-" + body : body
        }

        static func quoted(_ value: String) -> String {
            guard value.isEmpty || value.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "'" }) else { return value }
            let escaped = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\""
        }
    }

    /// What the matcher may look at beyond the connection itself.
    public struct Context: Sendable {
        /// Location terms and bare words match city and country only when locations are shown.
        public var showLocations: Bool
        /// Bare words also match the interface while its column is shown.
        public var searchesInterface: Bool
        public var interfaceNames: [NetworkInterface.Kind: String] = [:]
        /// Names of the rules and blocklists that decided connections, for `rule:` and `list:`.
        public var ruleNames: [UUID: String]
        public var listNames: [UUID: String]
        /// Country names as the app shows them, by code, matched next to the recorded English name.
        public var countryNames: [String: String]

        public init(showLocations: Bool = true, searchesInterface: Bool = false,
                    ruleNames: [UUID: String] = [:], listNames: [UUID: String] = [:], countryNames: [String: String] = [:]) {
            self.showLocations = showLocations
            self.searchesInterface = searchesInterface
            self.ruleNames = ruleNames
            self.listNames = listNames
            self.countryNames = countryNames
        }
    }

    public let text: String
    public let terms: [Term]

    public var isEmpty: Bool { terms.isEmpty }

    /// True when a term needs rule or blocklist names, so callers only look them up then.
    public var needsNames: Bool { terms.contains { $0.field == .rule || $0.field == .list } }

    public static func parse(_ text: String) -> ConnectionQuery {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let terms = parsed(scan(trimmed)).compactMap(\.term)
        return ConnectionQuery(text: trimmed, terms: terms)
    }

    // MARK: - Tokens

    /// Splits search text into the field terms the user has finished typing and the rest, as typed.
    ///
    /// A field term is finished once whitespace follows it. Bare words, unknown fields and the term still being typed
    /// stay in `rest`, which keeps a trailing space so typing can go on after it.
    public static func split(_ text: String) -> (tokens: [Term], rest: String) {
        let scanned = scan(text)
        let endsWithSpace = text.last?.isWhitespace ?? false
        var tokens: [Term] = []
        var rest: [String] = []
        for piece in parsed(scanned) {
            let isLast = piece.tokens.upperBound == scanned.count
            let finished = !scanned[piece.tokens.upperBound - 1].isOpen && (!isLast || endsWithSpace)
            if let term = piece.term, term.field != nil, finished {
                tokens.append(term)
            } else {
                rest.append(scanned[piece.tokens].map(\.raw).joined(separator: " "))
            }
        }
        var joined = rest.joined(separator: " ")
        if endsWithSpace, !joined.isEmpty { joined += " " }
        return (tokens, joined)
    }

    /// The search text for finished tokens followed by the text still in the field.
    public static func join(tokens: [Term], rest: String) -> String {
        guard !tokens.isEmpty else { return rest }
        let rest = rest.drop { $0.isWhitespace }
        return tokens.map(\.text).joined(separator: " ") + " " + rest
    }

    public struct Completion: Sendable, Hashable, Identifiable {
        /// What the suggestion list shows, such as `country:Germany`.
        public var label: String
        /// The whole field text once the suggestion is chosen.
        public var text: String
        public var id: String { text }
    }

    /// Suggestions for the word being typed at the end of `text`: field names while typing one, then values for that
    /// field from `values`, best match first.
    public static func completions(for text: String, limit: Int = 8, values: (Field) -> [String]) -> [Completion] {
        guard limit > 0, let last = scan(text).last, !(text.last?.isWhitespace ?? true) || last.isOpen else { return [] }
        let head = String(Array(text)[..<last.start])
        var word = last.raw
        var sign = ""
        if word.hasPrefix("-") { word.removeFirst(); sign = "-" }
        guard !word.isEmpty else { return [] }

        guard let colon = word.firstIndex(of: ":") else {
            let prefix = word.lowercased()
            return Field.allCases.filter { $0.rawValue.hasPrefix(prefix) }
                .prefix(limit)
                .map { Completion(label: "\(sign)\($0.rawValue):", text: "\(head)\(sign)\($0.rawValue):") }
        }
        guard let field = Field(rawValue: word[..<colon].lowercased()) else { return [] }
        var typed = String(word[word.index(after: colon)...])
        if let quote = typed.first, quote == "\"" || quote == "'" { typed.removeFirst() }
        if let quote = typed.last, quote == "\"" || quote == "'" { typed.removeLast() }
        let folded = typed.lowercased()

        var seen = Set<String>()
        var starts: [String] = [], contains: [String] = []
        for value in values(field) where !value.isEmpty {
            let v = value.lowercased()
            guard seen.insert(v).inserted else { continue }
            if folded.isEmpty || v.hasPrefix(folded) {
                starts.append(value)
                if starts.count == limit { break }
            } else if contains.count < limit && v.contains(folded) {
                contains.append(value)
            }
        }
        return (starts + contains).prefix(limit).map { value in
            let term = Term(field: field, value: value, isNegated: !sign.isEmpty)
            return Completion(label: term.text, text: head + term.text + " ")
        }
    }

    // MARK: - Matching

    public func matches(_ connection: Connection, in context: Context = Context()) -> Bool {
        terms.allSatisfy { term in
            let matched: Bool
            if let field = term.field {
                matched = Self.matches(field, term: term, connection: connection, context: context)
            } else {
                matched = Self.matchesText(term.foldedValue, connection, context)
            }
            return term.isNegated ? !matched : matched
        }
    }

    private static func matches(_ field: Field, term: Term, connection: Connection, context: Context) -> Bool {
        let endpoint = connection.endpoint
        let geo = endpoint.geo
        let value = term.value, folded = term.foldedValue

        switch field {
        case .app:
            return [connection.app.name, connection.app.bundleID ?? "", connection.app.path]
                .contains { $0.lowercased().contains(folded) }
        case .host:
            guard let host = endpoint.host else { return false }
            return Self.host(DomainName.normalize(host), matches: term)
        case .ip:
            if let cidr = term.cidr {
                guard let address = IPAddress(endpoint.ip) else { return false }
                return cidr.contains(address)
            }
            return endpoint.ip.lowercased().contains(folded)
        case .port:
            return String(endpoint.port) == value
                || PortServices.name(for: endpoint.port)?.lowercased() == folded
        case .proto:
            return endpoint.transport.rawValue == folded || endpoint.transport.title.lowercased() == folded
        case .country:
            guard context.showLocations, let geo else { return false }
            // Two Latin letters are a country code; anything longer starts the name or one of its words, so `de` and
            // `den` do not also find Sweden.
            if folded.utf8.count == 2 { return geo.countryCode.lowercased() == folded }
            return [geo.country, context.countryNames[geo.countryCode] ?? ""].contains { country in
                let name = country.lowercased()
                return name.indices.contains { i in
                    (i == name.startIndex || !name[name.index(before: i)].isLetter) && name[i...].hasPrefix(folded)
                }
            }
        case .city:
            guard context.showLocations, let geo else { return false }
            return geo.city.lowercased().contains(folded)
        case .verdict:
            // Connections are allowed or denied; `ask` parses but nothing recorded was undecided.
            return connection.verdict.action.rawValue == folded
        case .rule:
            guard let id = connection.verdict.matchedRuleID, let name = context.ruleNames[id] else { return false }
            return name.lowercased().contains(folded)
        case .list:
            guard let id = connection.verdict.matchedBlocklistID, let name = context.listNames[id] else { return false }
            return name.lowercased().contains(folded)
        case .dir:
            switch folded {
            case "in", "incoming": return connection.direction == .incoming
            case "out", "outgoing": return connection.direction == .outgoing
            default: return false
            }
        }
    }

    /// Match whole trailing labels, so `example.com` includes `chat.example.com` but not `notexample.com`,
    /// `example.com.evil.net` or `example.company.io`. Only the last label may be partial, as `chat.example.c` while typing.
    private static func host(_ host: String, matches term: Term) -> Bool {
        guard !term.foldedValue.isEmpty else { return false }
        // Only the suffix with the same number of labels can match.
        var dots = term.hostDots
        for i in host.indices.reversed() where host[i] == "." {
            if dots == 0 { return host[host.index(after: i)...].hasPrefix(term.foldedValue) }
            dots -= 1
        }
        return dots == 0 && host.hasPrefix(term.foldedValue)
    }

    /// Stop at the first match without building a lowercased array for every flow.
    private static func matchesText(_ needle: String, _ connection: Connection, _ context: Context) -> Bool {
        func contains(_ value: String) -> Bool {
            let folded = value.lowercased()
            // Most network fields are ASCII. Skip Unicode substring search on obvious misses,
            // but retain canonical equivalence for names containing non-ASCII characters.
            if let first = needle.utf8.first, !folded.utf8.contains(first),
               folded.utf8.allSatisfy({ $0 < 128 }) { return false }
            return folded.contains(needle)
        }
        let endpoint = connection.endpoint
        if contains(connection.app.name) || contains(endpoint.host ?? "") || contains(endpoint.ip)
            || contains(String(endpoint.port)) || contains(endpoint.transport.title)
            || contains(PortServices.name(for: endpoint.port) ?? "") { return true }
        if context.showLocations, let geo = endpoint.geo,
           contains(geo.city) || contains(geo.country) || contains(geo.countryCode)
            || contains(context.countryNames[geo.countryCode] ?? "") { return true }
        guard context.searchesInterface else { return false }
        let interface = connection.interface
        if contains(interface.name) || contains(interface.displayName) { return true }
        guard interface.kind != .other, let title = context.interfaceNames[interface.kind] else { return false }
        return contains("\(title) (\(interface.name))")
    }

    // MARK: - Parsing

    /// One term and the scanned tokens it came from: two for `app: "Google Chrome"`. A nil term was dropped,
    /// such as a field with no value.
    private struct Piece {
        let term: Term?
        let tokens: Range<Int>
    }

    private static func parsed(_ scanned: [ScannedToken]) -> [Piece] {
        var pieces: [Piece] = []
        var index = 0

        while index < scanned.count {
            let start = index
            let token = scanned[index]
            var rawBody = token.raw
            var valueBody = token.value
            var negated = false

            if valueBody.hasPrefix("-"), valueBody.count > 1 {
                negated = true
                valueBody.removeFirst()
                if rawBody.hasPrefix("-") { rawBody.removeFirst() }
            }

            guard !valueBody.isEmpty else {
                let term = token.raw.isEmpty ? nil : Term(field: nil, value: token.value)
                index += 1
                pieces.append(Piece(term: term, tokens: start..<index))
                continue
            }

            if let rawColon = rawBody.firstIndex(of: ":"),
               !rawBody[..<rawColon].contains(where: { $0 == "\"" || $0 == "'" }),
               let field = Field(rawValue: rawBody[..<rawColon].lowercased()) {
                let valueColon = valueBody.firstIndex(of: ":") ?? valueBody.startIndex
                var value = String(valueBody[valueBody.index(after: valueColon)...])

                // Also accept `app: "Google Chrome"` while leaving a following negated term alone.
                if value.isEmpty, index + 1 < scanned.count, !scanned[index + 1].raw.hasPrefix("-") {
                    index += 1
                    value = scanned[index].value
                }
                index += 1
                pieces.append(Piece(term: value.isEmpty ? nil : Term(field: field, value: value, isNegated: negated),
                                    tokens: start..<index))
                continue
            }

            index += 1
            pieces.append(Piece(term: Term(field: nil, value: valueBody, isNegated: negated), tokens: start..<index))
        }
        return pieces
    }

    private struct ScannedToken {
        let raw: String
        let value: String
        /// Offset of the token's first character in the scanned text.
        let start: Int
        /// The token ends inside a quote that was never closed.
        let isOpen: Bool
    }

    private static func canOpenQuote(in raw: String) -> Bool {
        raw.isEmpty || raw == "-" || raw.last == ":"
    }

    /// Splits on whitespace outside single or double quotes. Quotes and backslash escapes inside quotes
    /// are syntax, not part of the folded value. An unterminated quote consumes the rest of the input.
    private static func scan(_ input: String) -> [ScannedToken] {
        let characters = Array(input)
        var tokens: [ScannedToken] = []
        var index = 0

        while index < characters.count {
            while index < characters.count, characters[index].isWhitespace { index += 1 }
            guard index < characters.count else { break }

            let start = index
            var raw = ""
            var value = ""
            var quote: Character?

            while index < characters.count {
                let character = characters[index]
                if let activeQuote = quote {
                    if character == activeQuote {
                        quote = nil
                        raw.append(character)
                        index += 1
                    } else if character == "\\" && index + 1 < characters.count,
                              characters[index + 1] == activeQuote || characters[index + 1] == "\\" {
                        let escaped = characters[index + 1]
                        raw.append(character)
                        raw.append(escaped)
                        value.append(escaped)
                        index += 2
                    } else {
                        raw.append(character)
                        value.append(character)
                        index += 1
                    }
                } else if character.isWhitespace {
                    break
                } else if (character == "\"" || character == "'") && canOpenQuote(in: raw) {
                    quote = character
                    raw.append(character)
                    index += 1
                } else {
                    raw.append(character)
                    value.append(character)
                    index += 1
                }
            }

            tokens.append(ScannedToken(raw: raw, value: value, start: start, isOpen: quote != nil))
        }

        return tokens
    }
}

extension Connection {
    /// The flow was seen at some point inside `interval`.
    ///
    /// A single connection ran from first to last seen. Repeated connections are folded into one record that keeps
    /// only the first opening and the latest one (from `establishedAt` to `lastSeen`), so the time between them does
    /// not count. A blocked attempt keeps an earlier `establishedAt`, so it counts at `lastSeen` only.
    public func wasActive(in interval: ClosedRange<Date>) -> Bool {
        guard firstSeen <= interval.upperBound && lastSeen >= interval.lowerBound else { return false }
        guard connectionCount > 1 else { return true }
        let latestOpening = state == .blocked ? lastSeen : (establishedAt ?? lastSeen)
        return interval.contains(firstSeen) || latestOpening <= interval.upperBound
    }
}
