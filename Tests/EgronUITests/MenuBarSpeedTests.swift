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

    @Test func hiddenGraphDoesNotCollectHistory() {
        let m = AppModel.preview
        m.secondTick(1)
        #expect(m.speedHistory.count == 1)
        m.settings.menuBarShowsGraph = false
        m.secondTick(2)
        #expect(m.speedHistory.isEmpty)
        m.settings.menuBarShowsGraph = true
        m.settings.showMenuBarIcon = false
        m.secondTick(3)
        #expect(m.speedHistory.isEmpty)
    }

    @Test func graphGroupsFromNewestAndKeepsIndependentPeaks() {
        let history = (0..<31).map { RatePoint(received: Double($0), sent: Double(31 - $0)) }
        #expect(MenuBarSpeedImage.steps([]).isEmpty)
        #expect(MenuBarSpeedImage.steps(Array(history.prefix(4))) == [
            RatePoint(received: 0, sent: 31), RatePoint(received: 3, sent: 30)
        ])
        let steps = MenuBarSpeedImage.steps(history)
        #expect(steps.count == 10)
        #expect(steps.first == RatePoint(received: 3, sent: 30))
        #expect(steps.last == RatePoint(received: 30, sent: 3))
    }

    @Test func widthDependsOnlyOnLayout() {
        let history = (0..<30).map { RatePoint(received: Double($0 * 1000), sent: Double($0)) }
        for showsRates in [true, false] {
            for graph in [nil] + MenuBarGraphShape.allCases {
                for showsMode in [true, false] {
                    let layout = MenuBarSpeedImage.Layout(rates: showsRates, graph: graph, mode: showsMode)
                    var widths: Set<CGFloat> = []
                    for (rate, status) in [(0.0, FilterStatus.active), (4e12, .monitoringOnly)] {
                        widths.insert(MenuBarSpeedImage.image(history: history, received: rate, sent: rate, layout: layout, mode: .alert,
                                                              status: status, paused: false).size.width)
                    }
                    #expect(widths == [MenuBarSpeedImage.width(layout)])
                }
            }
        }
    }

    @Test func layoutIsNeverEmptyAndAllShapesShareOneWidth() {
        #expect(MenuBarSpeedImage.Layout(rates: false, graph: nil).rates)
        let widths = Set(MenuBarGraphShape.allCases.map { MenuBarSpeedImage.width(.init(rates: true, graph: $0)) })
        #expect(widths.count == 1)
        #expect(MenuBarSpeedImage.width(.init(rates: false, graph: .stream)) < MenuBarSpeedImage.width(.init(rates: true, graph: .stream)))
        #expect(MenuBarSpeedImage.width(.init(rates: true, graph: .stream)) < MenuBarSpeedImage.width(.init(rates: true, graph: .stream, mode: true)))
    }

    @Test func layoutFollowsSettings() {
        var settings = AppSettings()
        settings.menuBarShowsGraph = false
        #expect(MenuBarSpeedImage.Layout(settings) == .init(rates: true, graph: nil, mode: true))
        settings.menuBarShowsGraph = true
        settings.menuBarShowsRates = false
        settings.menuBarShowsMode = false
        settings.menuBarGraphShape = .bars
        #expect(MenuBarSpeedImage.Layout(settings) == .init(rates: false, graph: .bars, mode: false))
    }

    @Test func accessibilityNamesStatusAndBothDirections() {
        let paused = MenuBarSpeedImage.accessibilityText(received: 1_200_000, sent: 85_000, mode: .silentDeny, status: .active, paused: true)
        #expect(paused == "Egron, Silent Deny, Protection paused, upload 85 KB/s, download 1.2 MB/s")
        let off = MenuBarSpeedImage.accessibilityText(received: 0, sent: 0, mode: nil, status: .off, paused: false)
        #expect(off == "Egron, \(FilterStatus.off.text), upload \(Formatting.rate(0)), download \(Formatting.rate(0))")
    }

    @Test func graphShapeDefaultsToStreamAndEarlierSettingsKeepLines() throws {
        #expect(AppSettings().menuBarGraphShape == .stream)
        let earlier = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"showNetworkSpeed":true}"#.utf8))
        #expect(earlier.showNetworkSpeed)
        #expect(earlier.menuBarGraphShape == .lines)
        #expect(earlier.menuBarShowsRates && earlier.menuBarShowsGraph && earlier.menuBarShowsMode)
        let iconOnly = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"showNetworkSpeed":false}"#.utf8))
        #expect(!iconOnly.showNetworkSpeed)
        #expect(iconOnly.menuBarGraphShape == .stream)
        let unknown = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"showNetworkSpeed":true,"menuBarGraphShape":"spiral"}"#.utf8))
        #expect(unknown.menuBarGraphShape == .lines)

    }

    @Test func wholeMacRateComesFromInterfaceCountersWhenInjected() {
        let m = AppModel.preview
        var received: UInt64 = 1_000_000, sent: UInt64 = 500_000
        m.interfaceCounters = { [4: InterfaceCounters.Sample(received: received, sent: sent)] }
        m.handle(TrafficSampleEvent(app: T.slack, at: Date(), bytesIn: 10, bytesOut: 10))
        m.secondTick(1)
        #expect(m.liveInRate > 0 && m.liveInRate < 1000)
        received += 300_000; sent += 40_000
        m.secondTick(2)
        #expect(m.liveInRate > 1000)
        #expect(m.liveOutRate > 1000)
        #expect(m.liveInRate / m.liveOutRate > 7 && m.liveInRate / m.liveOutRate < 8)
    }

    @Test func missedReadDoesNotInflateTheNextRate() {
        let m = AppModel.preview
        m.interfaceCounters = { [4: .init(received: 100, sent: 50)] }
        m.secondTick(1)
        m.interfaceCounters = { nil }
        m.secondTick(2)
        m.interfaceCounters = { [4: .init(received: 9_000_000, sent: 500_000)] }
        m.handle(TrafficSampleEvent(app: T.slack, at: Date(), bytesIn: 10, bytesOut: 0))
        m.secondTick(3)
        #expect(m.liveInRate > 0 && m.liveInRate <= 40)
        #expect(m.liveOutRate == 0)
        m.secondTick(4)
        #expect(m.liveInRate == 0)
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
