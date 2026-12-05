import Foundation
import Testing
import EgronCore
@testable import EgronUI

@MainActor
@Suite("Menu bar network speed") struct MenuBarSpeedTests {
    @Test func formatsBothDirectionsAndClampsNegativeRates() {
        let text = MenuBarSpeedLabel.text(received: 1_200_000, sent: 85_000)
        #expect(text == "↓ 1.2 MB/s ↑ 85 KB/s")

        let idle = MenuBarSpeedLabel.text(received: 0, sent: 0)
        #expect(idle == "↓ 0 B/s ↑ 0 B/s")
        #expect(MenuBarSpeedLabel.text(received: -1, sent: -1) == idle)
    }

    @Test func settingIsOffByDefaultAndSurvivesEncoding() throws {
        var settings = AppSettings()
        #expect(settings.showNetworkSpeed == false)

        settings.showNetworkSpeed = true
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        #expect(decoded.showNetworkSpeed == true)
    }
}
