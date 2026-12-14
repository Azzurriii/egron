import Foundation

/// A parsed connection search. Parsing once produces all terms, including precompiled CIDRs.
///
/// Terms are combined with AND. A leading minus negates a term. A term with an unknown field stays
/// ordinary text, including its `unknown:value` spelling.
public struct ConnectionQuery: Sendable, Equatable {
    public enum Field: String, Sendable, CaseIterable {
        case app, host, ip, port, proto, country, city, verdict, dir
    }

    public struct Term: Sendable, Equatable {
        public var field: Field?
        public var value: String
        public var isNegated: Bool
        let foldedValue: String
        let cidr: CIDR?

        init(field: Field?, value: String, isNegated: Bool) {
            self.field = field
            self.value = value
            self.isNegated = isNegated
            self.foldedValue = value.lowercased()
            self.cidr = field == .ip ? CIDR(value) : nil
        }
    }

    /// What the matcher may look at beyond the connection itself.
    public struct Context: Sendable {
        /// Location terms and bare words match city and country only when locations are shown.
        public var showLocations: Bool
        /// Bare words also match the interface while its column is shown.
        public var searchesInterface: Bool

        public init(showLocations: Bool = true, searchesInterface: Bool = false) {
            self.showLocations = showLocations
            self.searchesInterface = searchesInterface
        }
    }

    public let text: String
    public let terms: [Term]

    public var isEmpty: Bool { terms.isEmpty }

    public static func parse(_ text: String) -> ConnectionQuery {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let scanned = scan(trimmed)
        var terms: [Term] = []
        var index = 0

        while index < scanned.count {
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
                if !token.raw.isEmpty {
                    terms.append(Term(field: nil, value: token.value, isNegated: false))
                }
                index += 1
                continue
            }

            if let rawColon = rawBody.firstIndex(of: ":"),
               !rawBody[..<rawColon].contains(where: { $0 == "\"" || $0 == "'" }) {
                let name = rawBody[..<rawColon].lowercased()
                if let field = Field(rawValue: name) {
                    let valueColon = valueBody.firstIndex(of: ":") ?? valueBody.startIndex
                    var value = String(valueBody[valueBody.index(after: valueColon)...])

                    // Also accept `app: "Google Chrome"` while leaving a following negated term alone.
                    if value.isEmpty, index + 1 < scanned.count, !scanned[index + 1].raw.hasPrefix("-") {
                        index += 1
                        value = scanned[index].value
                    }

                    if !value.isEmpty {
                        terms.append(Term(field: field, value: value, isNegated: negated))
                    }
                    index += 1
                    continue
                }
            }

            terms.append(Term(field: nil, value: valueBody, isNegated: negated))
            index += 1
        }

        return ConnectionQuery(text: trimmed, terms: terms)
    }

    public func matches(_ connection: Connection, in context: Context = Context()) -> Bool {
        let showLocations = context.showLocations
        let hasTextTerms = terms.contains { $0.field == nil }
        let genericFields = hasTextTerms ? Self.genericFields(connection, context: context) : []
        return terms.allSatisfy { term in
            let matched: Bool
            if let field = term.field {
                matched = Self.matches(field, value: term.value, folded: term.foldedValue,
                                       cidr: term.cidr, connection: connection, showLocations: showLocations)
            } else {
                matched = genericFields.contains { $0.contains(term.foldedValue) }
            }
            return term.isNegated ? !matched : matched
        }
    }

    private static func matches(_ field: Field, value: String, folded: String, cidr: CIDR?,
                                connection: Connection, showLocations: Bool) -> Bool {
        let endpoint = connection.endpoint
        let geo = endpoint.geo

        switch field {
        case .app:
            return [connection.app.name, connection.app.bundleID ?? "", connection.app.path]
                .contains { $0.lowercased().contains(folded) }
        case .host:
            guard let host = endpoint.host else { return false }
            return Self.host(DomainName.normalize(host), matches: DomainName.normalize(value))
        case .ip:
            if let cidr {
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
            guard showLocations, let geo else { return false }
            return geo.countryCode.lowercased() == folded || geo.country.lowercased().contains(folded)
        case .city:
            guard showLocations, let geo else { return false }
            return geo.city.lowercased().contains(folded)
        case .verdict:
            return connection.verdict.action.rawValue == folded
        case .dir:
            switch folded {
            case "in", "incoming": return connection.direction == .incoming
            case "out", "outgoing": return connection.direction == .outgoing
            default: return false
            }
        }
    }

    /// Match at a label boundary, so `example.com` includes `chat.example.com` but not `notexample.com`.
    /// A partial suffix such as `chat.example.c` also matches while the user is typing.
    private static func host(_ host: String, matches needle: String) -> Bool {
        guard !needle.isEmpty else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        for index in labels.indices {
            let suffix = labels[index...].joined(separator: ".")
            if suffix.hasPrefix(needle) { return true }
        }
        return false
    }

    /// Keep bare-word search identical to the original connection search.
    private static func genericFields(_ connection: Connection, context: Context) -> [String] {
        let endpoint = connection.endpoint
        var values = [
            connection.app.name,
            endpoint.host ?? "",
            endpoint.ip,
            String(endpoint.port),
            endpoint.transport.title,
            PortServices.name(for: endpoint.port) ?? "",
        ]
        if context.showLocations {
            values += [endpoint.geo?.city ?? "", endpoint.geo?.country ?? "", endpoint.geo?.countryCode ?? ""]
        }
        if context.searchesInterface { values += [connection.interface.name, connection.interface.displayName] }
        return values.map { $0.lowercased() }
    }

    private struct ScannedToken {
        let raw: String
        let value: String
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

            tokens.append(ScannedToken(raw: raw, value: value))
        }

        return tokens
    }
}
