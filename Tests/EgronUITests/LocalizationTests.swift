import Foundation
import Testing
import EgronCore

@Suite("Simplified Chinese localization") struct LocalizationTests {
    // SwiftPM does not package the Xcode app's resources. Load each language explicitly.
    private func language(_ code: String) throws -> Bundle {
        let resources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Resources/\(code).lproj")
        return try #require(Bundle(url: resources))
    }

    @Test func alertKeepsTheInitiatorFirstAndTranslatesEveryLifetime() throws {
        let zh = try language("zh-Hans")
        let app = "Egron", host = "github.com"
        #expect(String(localized: "\(app) wants to connect to \(host)", bundle: zh) == "Egron 想连接到 github.com")
        #expect(String(localized: "\(host) wants to connect to \(app)", bundle: zh) == "github.com 想连接到 Egron")
        for choice in AlertDecision.Remember.allCases {
            let label = zh.localizedString(forKey: choice.title, value: nil, table: nil)
            #expect(!label.isEmpty && label != choice.title)
        }
    }

    @Test func summaryPreservesDirectionScopeAndPort() throws {
        let zh = try language("zh-Hans")
        let en = try language("en")
        let app = AppIdentity(name: "Browser 100%", path: "/Applications/Browser.app", signing: .apple)
        let endpoint = Endpoint(host: "www.example.com", ip: "203.0.113.2", port: 8443, transport: .tcp)
        var alert = PendingAlert(app: app, endpoint: endpoint)
        var choice = AlertDecision(action: .allow, remember: .thirtyMinutes)
        #expect(choice.summary(for: alert, bundle: zh) == "此选择适用于 Browser 100% → example.com 内的任意服务器，端口 8443，持续 30 分钟。")
        #expect(choice.summary(for: alert, bundle: en).hasSuffix("on port 8443, for 30 minutes."))
        alert.direction = .incoming
        choice.serverScope = .host
        choice.portScope = .any
        choice.remember = .once
        #expect(choice.summary(for: alert, bundle: zh) == "此选择适用于 www.example.com → Browser 100%，任意端口，仅限本次连接。")
        choice.serverScope = .any
        for lifetime in AlertDecision.Remember.allCases {
            choice.remember = lifetime
            let summary = choice.summary(for: alert, bundle: zh)
            #expect(summary.hasPrefix("此选择适用于 任意服务器 → Browser 100%，任意端口，"))
            #expect(!summary.contains("for ") && !summary.contains("until "))
        }
    }

    @Test func protectionToggleAndMonitorSearchHaveDifferentMeanings() throws {
        let zh = try language("zh-Hans")
        let en = try language("en")
        #expect(String(localized: "Protection.FilterConnections", bundle: zh) == "启用连接过滤")
        #expect(String(localized: "Filter connections", bundle: zh) == "筛选连接")
        #expect(String(localized: "Protection.FilterConnections", bundle: en) == "Filter connections")
        #expect(String(localized: "Filter connections", bundle: en) == "Filter connections")
    }
}
