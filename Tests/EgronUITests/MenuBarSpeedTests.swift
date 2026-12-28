import AppKit
import SwiftUI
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
        for n in 1...39 {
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
        for n in 1...3 { m.secondTick(n) }
        #expect(m.speedHistory.count == 3)
        m.settings.menuBarShowsGraph = false
        m.secondTick(4)
        #expect(m.speedHistory.isEmpty)
        m.settings.menuBarShowsGraph = true
        m.settings.showMenuBarIcon = false
        m.secondTick(5)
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

    @Test func activityBarsCompareCombinedTrafficToTheVisibleAverage() {
        let idle = RatePoint(received: 0, sent: 0)
        let upload = RatePoint(received: 0, sent: 600)
        let download = RatePoint(received: 600, sent: 0)
        #expect(MenuBarSpeedImage.activityLevels([]).isEmpty)
        #expect(MenuBarSpeedImage.activityLevels([idle]) == [0])
        #expect(MenuBarSpeedImage.activityLevels([upload, download]) == [1.0 / 3, 1.0 / 3])
        let burst = RatePoint(received: 60_000, sent: 0)
        let levels = MenuBarSpeedImage.activityLevels(Array(repeating: upload, count: 9) + [burst])
        #expect(levels.last == 1)
        #expect(levels.dropLast().allSatisfy { $0 < 0.1 })
    }

    @Test func activityBarsKeepTenCompleteThirtySecondAverages() {
        let model = AppModel.preview
        model.settings.menuBarGraphShape = .activityBars
        model.handle(TrafficSampleEvent(app: T.slack, at: Date(), bytesIn: 600, bytesOut: 300))
        model.secondTick(1)
        let first = model.menuBarRate
        for n in 2...29 { model.secondTick(n) }
        #expect(model.activityHistory.isEmpty)
        model.secondTick(30)
        let average = RatePoint(received: first.received / 30, sent: first.sent / 30)
        model.settings.menuBarGraphShape = .bars
        #expect(model.activityHistory == [average])
        for n in 31...329 { model.secondTick(n) }
        model.settings.menuBarGraphShape = .activityBars
        #expect(model.activityHistory.count == 10)
        #expect(model.activityHistory.first == average)
        model.secondTick(330)
        #expect(model.activityHistory == Array(repeating: RatePoint(received: 0, sent: 0), count: 10))
        model.settings.menuBarShowsGraph = false
        model.secondTick(331)
        #expect(model.activityHistory.isEmpty)
        #expect(model.pendingMenuBarSamples.isEmpty)
    }

    @Test func activityBarsStackUploadAboveDownloadUnlessMonochrome() throws {
        var layout = MenuBarSpeedImage.Layout(rates: false, graph: .activityBars)
        #expect(!layout.usesLiveRate)
        let point = RatePoint(received: 1000, sent: 1000)
        for mono in [false, true] {
            layout.monochrome = mono
            let image = MenuBarSpeedImage.image(history: [point], current: point, layout: layout,
                                                mode: .alert, status: .active, paused: false)
            let renderer = ImageRenderer(content: Image(nsImage: image).foregroundStyle(.black))
            renderer.scale = 2
            let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
            let x = bitmap.pixelsWide - 3
            let top = try #require(bitmap.colorAt(x: x, y: 32)?.usingColorSpace(.sRGB))
            let bottom = try #require(bitmap.colorAt(x: x, y: 38)?.usingColorSpace(.sRGB))
            if mono {
                #expect(top == bottom)
            } else {
                #expect(top.redComponent > top.blueComponent)
                #expect(bottom.blueComponent > bottom.redComponent)
            }
        }
    }

    @Test func meterLightsWholeSegmentsAndCapsAtTen() {
        #expect(MenuBarSpeedImage.meterLevel(0) == 0)
        #expect(MenuBarSpeedImage.meterLevel(1) == 1)
        #expect(MenuBarSpeedImage.meterLevel(24_000) == 4)
        #expect(MenuBarSpeedImage.meterLevel(1_700_000) == 8)
        #expect(MenuBarSpeedImage.meterLevel(1e12) == 10)
        #expect(MenuBarSpeedImage.width(.init(rates: false, graph: .trafficMeter)) == 56)
    }

    @Test func trafficMeterIgnoresEarlierUploadPeaks() throws {
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"menuBarGraphShape":"compactBars"}"#.utf8))
        #expect(settings.menuBarGraphShape == .trafficMeter)
        #expect(settings.menuBarGraphShape.localizedTitle == "Traffic Meter")
        let layout = MenuBarSpeedImage.Layout(rates: false, graph: .trafficMeter)
        func render(_ history: [RatePoint]) -> NSImage {
            MenuBarSpeedImage.image(history: history, current: .init(received: 0, sent: 0), layout: layout,
                                    mode: .alert, status: .monitoringOnly, paused: false)
        }
        let idle = render([])
        let afterUpload = render([.init(received: 0, sent: 24_000), .init(received: 0, sent: 0)])
        #expect(afterUpload.accessibilityDescription == idle.accessibilityDescription)
        #expect(afterUpload.tiffRepresentation == idle.tiffRepresentation)
    }

    @Test func allGraphsUseTwentyPointsWithOnePointInsets() throws {
        let peak = RatePoint(received: 24_000, sent: 24_000)
        let history = Array(repeating: peak, count: 6) + Array(repeating: RatePoint(received: 0, sent: 0), count: 6)
        for shape in MenuBarGraphShape.allCases {
            let image = MenuBarSpeedImage.image(history: history, current: peak,
                                                layout: .init(rates: false, graph: shape), mode: .alert, status: .active, paused: false)
            for scale in [1, 2] {
                let renderer = ImageRenderer(content: Image(nsImage: image))
                renderer.scale = CGFloat(scale)
                let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
                let rows = (0..<bitmap.pixelsHigh).filter { y in
                    (0..<bitmap.pixelsWide).contains { x in (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0 }
                }
                #expect(bitmap.pixelsHigh == 22 * scale)
                #expect(rows.first == scale)
                #expect(rows.last == 21 * scale - 1)
            }
        }
    }

    @Test func widthDependsOnlyOnLayout() {
        let history = (0..<30).map { RatePoint(received: Double($0 * 1000), sent: Double($0)) }
        for showsRates in [true, false] {
            for graph in [nil] + MenuBarGraphShape.allCases {
                for showsMode in [true, false] {
                    let layout = MenuBarSpeedImage.Layout(rates: showsRates, graph: graph, mode: showsMode)
                    var widths: Set<CGFloat> = []
                    for (rate, status) in [(0.0, FilterStatus.active), (4e12, .monitoringOnly)] {
                        widths.insert(MenuBarSpeedImage.image(history: history, current: .init(received: rate, sent: rate), layout: layout, mode: .alert,
                                                              status: status, paused: false).size.width)
                    }
                    #expect(widths == [MenuBarSpeedImage.width(layout)])
                }
            }
        }
    }

    @Test func layoutKeepsActivityBarsCompactAndOtherStylesAligned() {
        #expect(MenuBarSpeedImage.Layout(rates: false, graph: nil).rates)
        for rates in [true, false] {
            for mode in [true, false] {
                let widths = Set(MenuBarGraphShape.allCases.filter { $0 != .activityBars }.map {
                    MenuBarSpeedImage.width(.init(rates: rates, graph: $0, mode: mode))
                })
                #expect(widths.count == 1)
                let compact = MenuBarSpeedImage.width(.init(rates: rates, graph: .activityBars, mode: mode))
                #expect(widths == [compact + 17])
            }
        }
        #expect(MenuBarSpeedImage.width(.init(rates: false, graph: .stream)) < MenuBarSpeedImage.width(.init(rates: true, graph: .stream)))
        #expect(MenuBarSpeedImage.width(.init(rates: true, graph: .stream)) < MenuBarSpeedImage.width(.init(rates: true, graph: .stream, mode: true)))
    }

    @Test func liveRatesChangeWithoutMovingCompletedGraphIntervals() {
        let m = AppModel.preview
        for n in 1...3 { m.secondTick(n) }
        let first = m.speedHistory
        #expect(first.count == 3)
        m.handle(TrafficSampleEvent(app: T.slack, at: Date(), bytesIn: 500, bytesOut: 0))
        m.secondTick(4)
        #expect(m.menuBarRate.received > 0)
        #expect(m.speedHistory == first)
        m.secondTick(5)
        #expect(m.menuBarRate.received == 0)
        #expect(m.speedHistory == first)
        m.secondTick(6)
        #expect(m.speedHistory.count == 6)
        #expect(MenuBarSpeedImage.steps(m.speedHistory).first == first.first)
    }

    @Test func meterFollowsLiveRatesWhileHistoryKeepsSpikes() {
        let m = AppModel.preview
        m.settings.menuBarGraphShape = .trafficMeter
        m.handle(TrafficSampleEvent(app: T.slack, at: Date(), bytesIn: 500, bytesOut: 0))
        m.secondTick(1)
        let peak = m.liveInRate
        #expect(peak > 0)
        m.secondTick(2)
        #expect(m.speedHistory.isEmpty)
        #expect(m.liveInRate == 0)
        m.handle(TrafficSampleEvent(app: T.slack, at: Date(), bytesIn: 0, bytesOut: 500))
        m.secondTick(3)
        #expect(m.menuBarRate.sent == m.liveOutRate)
        #expect(MenuBarSpeedImage.steps(m.speedHistory) == [RatePoint(received: peak, sent: m.liveOutRate)])
        m.secondTick(4)
        #expect(m.menuBarRate.sent == 0)
        #expect(m.speedHistory.count == 3)
    }

    @Test func ratesOnlyFollowEachSecond() {
        let m = AppModel.preview
        m.settings.menuBarShowsGraph = false
        for n in 1...3 {
            m.handle(TrafficSampleEvent(app: T.slack, at: Date(), bytesIn: 500, bytesOut: 0))
            m.secondTick(n)
            #expect(m.menuBarRate.received == m.liveInRate)
        }
        #expect(m.speedHistory.isEmpty)
        m.secondTick(4)
        #expect(m.menuBarRate.received == 0)
    }

    @Test func monochromeUsesTemplateRenderingAndSettingsRoundTrip() throws {
        var settings = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(!settings.menuBarMonochrome)
        settings.menuBarGraphShape = .trafficMeter
        settings.menuBarMonochrome = true
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded == settings)
        let current = RatePoint(received: 1000, sent: 500)
        for shape in MenuBarGraphShape.allCases {
            settings.menuBarGraphShape = shape
            let image = MenuBarSpeedImage.image(history: [current], current: current,
                                                layout: .init(settings), mode: .alert, status: .active, paused: false)
            #expect(image.isTemplate)
            #expect(image.tiffRepresentation != nil)
        }
    }

    @Test func graphHasNoFilterStatusDashes() throws {
        for shape in MenuBarGraphShape.allCases {
            let layout = MenuBarSpeedImage.Layout(rates: false, graph: shape)
            func render(_ status: FilterStatus) throws -> Data {
                let image = MenuBarSpeedImage.image(history: [], current: .init(received: 0, sent: 0), layout: layout,
                                                    mode: .alert, status: status, paused: false)
                return try #require(image.tiffRepresentation)
            }
            let active = try render(.active)
            let monitoring = try render(.monitoringOnly)
            #expect(active == monitoring)
        }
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
        #expect(paused == "Egron, Silent Deny, Protection paused, upload \(Formatting.rate(85_000)), download \(Formatting.rate(1_200_000))")
        let off = MenuBarSpeedImage.accessibilityText(received: 0, sent: 0, mode: nil, status: .off, paused: false)
        #expect(off == "Egron, \(FilterStatus.off.localizedText), upload \(Formatting.rate(0)), download \(Formatting.rate(0))")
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
