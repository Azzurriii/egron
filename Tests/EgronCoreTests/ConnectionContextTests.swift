import Foundation
import Testing
@testable import EgronCore

struct ConnectionContextTests {
    let endpoint = Endpoint(host: "api.raycast.com", ip: "", port: 443, transport: .tcp)

    @Test func catalog() {
        let catalog = ServiceCatalog.bundled
        #expect(catalog.lookup("I.SCDN.CO.")?.name == "Spotify")
        #expect(catalog.lookup("mail.google.com")?.name == "Gmail")
        for host in ["notslack.com", "x.cloudfront.net", "s3.amazonaws.com", "x.github.io", "slack.com.invalid"] {
            #expect(catalog.lookup(host) == nil)
        }
        let c = Connection(app: Fx.slack, endpoint: endpoint, verdict: Verdict(action: .allow, source: .oneTimeDecision, reason: ""))
        #expect(ConnectionQuery.parse("service:raycast").matches(c, in: .init()))
        #expect(!ConnectionQuery.parse("service:slack").matches(c, in: .init()))
    }

    @Test func policies() throws {
        let rows = [
            ["Host": "*", "Purpose": "General"],
            ["Host": "*.raycast.com, raycast.app", "Port": "443", "NetworkProtocol": "TCP", "Purpose": "Account"],
            ["Host": "api.raycast.com", "Port": "443", "Purpose": "Exact", "DenyConsequences": "Impact"]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: ["Connections": rows], format: .xml, options: 0)
        let policy = try #require(InternetAccessPolicy(data: data, translations: ["Exact": "Localized"]))
        #expect(policy.match(endpoint, direction: .outgoing)?.purpose == "Localized")
        #expect(policy.match(endpoint, direction: .incoming) == nil)
        var target = endpoint
        target.host = "other.raycast.com"
        #expect(policy.match(target, direction: .outgoing)?.purpose == "Account")
        target.transport = .udp
        #expect(policy.match(target, direction: .outgoing)?.purpose == "General")
        target.host = "api.raycast.com"
        target.port = 80
        #expect(policy.match(target, direction: .outgoing)?.purpose == "General")
        #expect(InternetAccessPolicy(data: Data([1, 2])) == nil)
        #expect(InternetAccessPolicy(data: Data(count: InternetAccessPolicy.limit + 1)) == nil)
        let many = try PropertyListSerialization.data(fromPropertyList: ["Connections": Array(repeating: rows[0], count: 257)], format: .binary, options: 0)
        #expect(InternetAccessPolicy(data: many) == nil)
    }

    @Test func installedPolicy() async throws {
        let path = "/Applications/Raycast.app/Contents/MacOS/Raycast"
        guard FileManager.default.fileExists(atPath: "/Applications/Raycast.app/Contents/Resources/InternetAccessPolicy.plist") else { return }
        var app = AppIdentityResolver.offlineIdentity(executablePath: path)
        let result = await DeveloperPolicies.shared.explanation(app: app, endpoint: endpoint, direction: .outgoing)
        #expect(result?.consequences?.isEmpty == false)
        app.signing = .adHoc
        #expect(await DeveloperPolicies.shared.explanation(app: app, endpoint: endpoint, direction: .outgoing) == nil)
    }

    @Test func watch() {
        var ledger = TrafficLedger()
        var app = Fx.node
        app.signing.cdhash = "01"
        let pin = app.ref()
        app.signing.cdhash = "02"
        let now = Fx.t0
        let old = now.addingTimeInterval(-8 * 86400)
        var flows = (0..<6).map { index in
            var target = endpoint
            target.port += UInt16(index)
            target.geo = GeoLocation(country: "Germany", countryCode: "DE", latitude: 51, longitude: 10)
            return Connection(app: app, endpoint: target, firstSeen: old, verdict: Verdict(action: .allow, source: .oneTimeDecision, reason: ""))
        }
        flows[0].firstSeen = now
        flows[0].lastSeen = now
        flows[0].endpoint.geo = GeoLocation(country: "Vietnam", countryCode: "VN", latitude: 16, longitude: 108)
        func report(_ locations: Bool) -> ActivityWatch {
            ActivityWatch(ledger: ledger, connections: flows, pins: [pin], showLocations: locations, now: now)
        }
        let volume: UInt64 = 105_000_000
        ledger.record(app: app, at: now, bytesOut: volume, connections: 1)
        for day in 1...6 { ledger.record(app: app, at: now.addingTimeInterval(Double(-day * 86400)), bytesOut: 1) }
        #expect(report(true).findings.isEmpty)
        ledger.record(app: app, at: old, bytesOut: 1)
        #expect(report(true).today.bytesOut == volume)
        #expect(report(true).findings.first?.signals == [.upload(bytes: volume, typical: 1), .country("Vietnam"), .changedProgram])
        #expect(report(false).findings.first?.signals == [.upload(bytes: volume, typical: 1), .changedProgram])
    }
}
