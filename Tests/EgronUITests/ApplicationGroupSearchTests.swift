import Foundation
import Testing
import EgronCore
@testable import EgronUI

@MainActor
@Suite("Application group search") struct ApplicationGroupSearchTests {
    @Test func aGroupNameFindsItsApplications() throws {
        let m = AppModel(store: try Store(location: .memory), evaluator: CachedRuleEvaluator())
        m.bootstrapDefaults()
        m.handle(.opened(T.flow(T.slack, host: "a.chat.example", ip: "203.0.113.1")))
        m.refreshConnections()
        m.addAppGroup(name: "Messengers", members: [T.slack.ref()])
        m.searchText = "messen"
        #expect(m.applications(applySearch: true).map(\.app.id) == [T.slack.id])
        m.navigate(to: .applications)
        #expect(m.applicationsGroupID == nil)
    }
}
