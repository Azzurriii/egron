import AppKit
import SwiftUI
import UniformTypeIdentifiers
import EgronCore

/// What can be exported from the Traffic screen. Every export is built from the report on screen.
enum TrafficExportKind: CaseIterable, Identifiable {
    case seriesCSV, applicationsCSV, destinationsCSV, reportJSON
    var id: Self { self }

    var menuTitle: String {
        switch self {
        case .seriesCSV: "Traffic Over Time (CSV)…"
        case .applicationsCSV: "Applications (CSV)…"
        case .destinationsCSV: "Destinations and Countries (CSV)…"
        case .reportJSON: "Full Report (JSON)…"
        }
    }
    var systemImage: String { self == .reportJSON ? "curlybraces" : "tablecells" }
    var contentType: UTType { self == .reportJSON ? .json : .commaSeparatedText }
    var fileExtension: String { self == .reportJSON ? "json" : "csv" }
    var fileSuffix: String {
        switch self {
        case .seriesCSV: "over-time"
        case .applicationsCSV: "applications"
        case .destinationsCSV: "destinations"
        case .reportJSON: "report"
        }
    }
}

enum TrafficExporter {
    static func data(for kind: TrafficExportKind, report: TrafficReport, now: Date = Date()) throws -> Data {
        switch kind {
        case .seriesCSV: return Data(seriesCSV(report).utf8)
        case .applicationsCSV: return Data(applicationsCSV(report).utf8)
        case .destinationsCSV: return Data(destinationsCSV(report).utf8)
        case .reportJSON: return try json(report, now: now)
        }
    }

    static func fileName(for kind: TrafficExportKind, report: TrafficReport) -> String {
        let app = report.appID == nil ? "" : "-app"
        return "Egron-traffic-\(report.range.label)\(app)-\(kind.fileSuffix).\(kind.fileExtension)"
    }

    // MARK: CSV

    /// RFC 4180 field quoting.
    static func field(_ s: String) -> String {
        s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
    }
    private static func row(_ fields: [String]) -> String { fields.map(field).joined(separator: ",") + "\r\n" }
    private static func iso(_ d: Date) -> String { d.formatted(.iso8601) }

    static func seriesCSV(_ r: TrafficReport) -> String {
        var s = row(["bucket_start", "bytes_in", "bytes_out", "connections", "denied"])
        for x in r.samples { s += row([iso(x.bucketStart), String(x.bytesIn), String(x.bytesOut), String(x.connections), String(x.denied)]) }
        return s
    }

    static func applicationsCSV(_ r: TrafficReport) -> String {
        var s = row(["application", "identifier", "bytes_in", "bytes_out", "bytes_total"])
        for a in r.topApps { s += row([a.app.name, a.app.id, String(a.bytesIn), String(a.bytesOut), String(a.total)]) }
        return s
    }

    static func destinationsCSV(_ r: TrafficReport) -> String {
        var s = row(["kind", "name", "country_code", "connections", "denied"])
        for d in r.topDestinations { s += row(["destination", d.host, d.countryCode, String(d.connections), d.denied ? "yes" : "no"]) }
        for c in r.countries { s += row(["country", c.country, c.countryCode, String(c.connections), String(c.denied)]) }
        return s
    }

    // MARK: JSON

    nonisolated private struct Document: Encodable, Sendable {
        struct Totals: Encodable, Sendable { let bytesIn: UInt64, bytesOut: UInt64, connections: Int, denied: Int }
        struct Sample: Encodable, Sendable { let bucketStart: Date, bytesIn: UInt64, bytesOut: UInt64, connections: Int, denied: Int }
        struct App: Encodable, Sendable { let id: String, name: String, bundleID: String?, bytesIn: UInt64, bytesOut: UInt64 }
        struct Destination: Encodable, Sendable { let host: String, countryCode: String, connections: Int, denied: Bool }
        struct Country: Encodable, Sendable { let countryCode: String, country: String, connections: Int, denied: Int, bytes: UInt64 }
        let generatedAt: Date
        let range: String
        let rangeTitle: String
        let applicationFilter: String?
        let totals: Totals
        let samples: [Sample]
        let applications: [App]
        let destinations: [Destination]
        let countries: [Country]
    }

    static func json(_ r: TrafficReport, now: Date) throws -> Data {
        let doc = Document(
            generatedAt: now, range: r.range.label, rangeTitle: r.range.title, applicationFilter: r.appID,
            totals: .init(bytesIn: r.totals.bytesIn, bytesOut: r.totals.bytesOut, connections: r.totals.connections, denied: r.totals.denied),
            samples: r.samples.map { .init(bucketStart: $0.bucketStart, bytesIn: $0.bytesIn, bytesOut: $0.bytesOut, connections: $0.connections, denied: $0.denied) },
            applications: r.topApps.map { .init(id: $0.app.id, name: $0.app.name, bundleID: $0.app.bundleID, bytesIn: $0.bytesIn, bytesOut: $0.bytesOut) },
            destinations: r.topDestinations.map { .init(host: $0.host, countryCode: $0.countryCode, connections: $0.connections, denied: $0.denied) },
            countries: r.countries.map { .init(countryCode: $0.countryCode, country: $0.country, connections: $0.connections, denied: $0.denied, bytes: $0.bytes) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(doc)
    }

    // MARK: Save panel

    /// Asks where to save, then writes. Returns an error to show (nil when saved or cancelled).
    static func save(_ kind: TrafficExportKind, report: TrafficReport) -> ModelError? {
        let panel = NSSavePanel()
        panel.title = "Export Traffic"
        panel.prompt = "Export"
        panel.allowedContentTypes = [kind.contentType]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = fileName(for: kind, report: report)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            try data(for: kind, report: report).write(to: url, options: .atomic)
            return nil
        } catch {
            return ModelError(title: "Couldn’t export traffic", message: error.localizedDescription)
        }
    }
}
