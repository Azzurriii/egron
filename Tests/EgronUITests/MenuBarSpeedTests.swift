import Foundation
import Testing
import EgronCore
@testable import EgronUI

@MainActor
@Suite("Menu bar network speed") struct MenuBarSpeedTests {
    @Test func historyIsRecordedOnlyWhileShownAndKeepsThirtySeconds() {
        let m = AppModel.preview
        m.settings.showNetworkSpeed = false
        m.secondTick(1)
        #expect(m.speedHistory.isEmpty)

        m.settings.showNetworkSpeed = true
        for n in 0..<40 {
            m.handle(TrafficSampleEvent(app: T.slack, at: Date(), bytesIn: UInt64(n), bytesOut: 1))
            m.secondTick(n)
        }
        #expect(m.speedHistory.count == MenuBarSpeedImage.historyLength)
        #expect(m.speedHistory.last?.received == m.liveInRate)

        m.settings.showNetworkSpeed = false
        m.secondTick(41)
        #expect(m.speedHistory.isEmpty)
    }

    @Test func widthDependsOnlyOnLayout() {
        let rates: [Double] = [0, 999, 85_000, 1_200_000, 99_900_000, 4e12]
        let history = (0..<45).map { RatePoint(received: Double($0 * 1000), sent: Double($0)) }
        let statuses: [FilterStatus] = [.active, .off, .monitoringOnly, .unavailable(reason: "Not approved")]
        let graphs: [MenuBarGraphShape?] = [nil] + MenuBarGraphShape.allCases
        for showsRates in [true, false] {
            for graph in graphs {
                let layout = MenuBarSpeedImage.Layout(rates: showsRates, graph: graph)
                var widths: Set<CGFloat> = []
                for rate in rates {
                    for status in statuses {
                        for paused in [false, true] {
                            for h in [[], Array(history.prefix(1)), Array(history.suffix(30))] {
                                widths.insert(MenuBarSpeedImage.image(history: h, received: rate, sent: rate, layout: layout,
                                                                      status: status, paused: paused).size.width)
                            }
                        }
                    }
                }
                #expect(widths == [MenuBarSpeedImage.width(layout)])
            }
        }
    }

    @Test func layoutIsNeverEmptyAndAllShapesShareOneWidth() {
        #expect(MenuBarSpeedImage.Layout(rates: false, graph: nil).rates)
        let widths = Set(MenuBarGraphShape.allCases.map { MenuBarSpeedImage.width(.init(rates: true, graph: $0)) })
        #expect(widths.count == 1)
        #expect(MenuBarSpeedImage.width(.init(rates: false, graph: .stream)) < MenuBarSpeedImage.width(.init(rates: true, graph: .stream)))
    }

    @Test func layoutFollowsSettings() {
        var settings = AppSettings()
        settings.menuBarShowsGraph = false
        #expect(MenuBarSpeedImage.Layout(settings) == .init(rates: true, graph: nil))
        settings.menuBarShowsGraph = true
        settings.menuBarShowsRates = false
        settings.menuBarGraphShape = .bars
        #expect(MenuBarSpeedImage.Layout(settings) == .init(rates: false, graph: .bars))
    }

    @Test func accessibilityNamesStatusAndBothDirections() {
        let paused = MenuBarSpeedImage.accessibilityText(received: 1_200_000, sent: 85_000, status: .active, paused: true)
        #expect(paused == "Egron, Protection paused, upload 85 KB/s, download 1.2 MB/s")
        let off = MenuBarSpeedImage.accessibilityText(received: 0, sent: 0, status: .off, paused: false)
        #expect(off == "Egron, \(FilterStatus.off.text), upload \(Formatting.rate(0)), download \(Formatting.rate(0))")
    }

    @Test func graphShapeDefaultsToStreamAndEarlierSettingsKeepLines() throws {
        #expect(AppSettings().menuBarGraphShape == .stream)
        let earlier = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"showNetworkSpeed":true}"#.utf8))
        #expect(earlier.showNetworkSpeed)
        #expect(earlier.menuBarGraphShape == .lines)
        #expect(earlier.menuBarShowsRates && earlier.menuBarShowsGraph)
        let iconOnly = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"showNetworkSpeed":false}"#.utf8))
        #expect(!iconOnly.showNetworkSpeed)
        #expect(iconOnly.menuBarGraphShape == .stream)
        let unknown = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"showNetworkSpeed":true,"menuBarGraphShape":"spiral"}"#.utf8))
        #expect(unknown.menuBarGraphShape == .lines)

    }

    @Test func iconNamesFilterStatus() {
        #expect(MenuBarIcon.accessibilityText(status: .active, paused: false) == "Egron, Filter active")
        #expect(MenuBarIcon.accessibilityText(status: .active, paused: true) == "Egron, Protection paused")
        #expect(MenuBarIcon.accessibilityText(status: .monitoringOnly, paused: false) == "Egron, \(FilterStatus.monitoringOnly.text)")
        for (paused, filtering) in [(false, true), (true, true), (false, false)] {
            let image = MenuBarIcon.image(paused: paused, filtering: filtering)
            #expect(image.isTemplate)
            #expect(image.size == MenuBarIcon.image(paused: false, filtering: true).size)
        }
    }

    @Test func wholeMacRateComesFromInterfaceCountersWhenInjected() {
        let m = AppModel.preview
        var received: UInt64 = 1_000_000, sent: UInt64 = 500_000
        m.interfaceCounters = { [4: InterfaceCounters.Sample(received: received, sent: sent)] }
        m.handle(TrafficSampleEvent(app: T.slack, at: Date(), bytesIn: 10, bytesOut: 10))
        m.secondTick(1)
        // The first snapshot has nothing to compare with, so the backend's reports stand in.
        #expect(m.liveInRate > 0 && m.liveInRate < 1000)
        received += 300_000; sent += 40_000
        m.secondTick(2)
        #expect(m.liveInRate > 1000)
        #expect(m.liveOutRate > 1000)
        #expect(m.liveInRate / m.liveOutRate > 7 && m.liveInRate / m.liveOutRate < 8)
    }

    @Test func detailsAreOnByDefaultAndSurviveEncoding() throws {
        var settings = AppSettings()
        #expect(settings.showNetworkSpeed == true)

        settings.showNetworkSpeed = true
        settings.menuBarShowsRates = false
        settings.menuBarGraphShape = .bars
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        #expect(decoded.showNetworkSpeed == true)
        #expect(decoded.menuBarShowsRates == false)
        #expect(decoded.menuBarGraphShape == .bars)
    }
}
