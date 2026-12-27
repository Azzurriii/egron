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

    @Test func protectionToggleAndMonitorSearchHaveDifferentMeanings() throws {
        let zh = try language("zh-Hans")
        let en = try language("en")
        #expect(String(localized: "Protection.FilterConnections", bundle: zh) == "启用连接过滤")
        #expect(String(localized: "Filter connections", bundle: zh) == "筛选连接")
        #expect(String(localized: "Protection.FilterConnections", bundle: en) == "Filter connections")
        #expect(String(localized: "Filter connections", bundle: en) == "Filter connections")
    }
}
