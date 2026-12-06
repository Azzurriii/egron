import Foundation
import EgronCore

/// Top to bottom evaluation: the order of rules and blocklists as the list shows it (`evaluationOrder`, nil while
/// precedence decides). Separators are its contiguous sections.
extension AppModel {
    public var isTopToBottom: Bool { evaluationOrder != nil }

    /// The order switching on would start from: precedence, with each separator's rules gathered.
    var startingOrder: [UUID] {
        let start = RuleEngine.precedenceOrder(rules: rules, blocklists: blocklists)
        return EvaluationOrder.reconciled(start, rules: rules, blocklists: blocklists, atTop: isPlacedAtTop, section: section)
    }

    public func setTopToBottom(_ on: Bool) {
        guard on != isTopToBottom else { return }
        orderHistory = []
        evaluationOrder = on ? startingOrder : nil
        recordPlaces()
    }

    /// How many recorded connections would be decided differently after switching on.
    func connectionsChangedByTopToBottom() -> Int {
        var now = engineConfiguration
        now.monitorOnly = false
        var next = now
        next.order = startingOrder
        let before = RuleEngine(now), after = RuleEngine(next, reusing: before)
        return connections.count { c in
            let request = ConnectionRequest(app: c.app, endpoint: c.endpoint, direction: c.direction, interface: c.interface)
            return before.evaluate(request).action != after.evaluate(request).action
        }
    }

    /// New rules and lists get a place, gone ones are dropped, separators stay in one piece.
    func reconcileOrder() {
        guard isLoaded, let order = evaluationOrder else { return }
        let next = EvaluationOrder.reconciled(order, rules: rules, blocklists: blocklists, atTop: isPlacedAtTop, section: section,
                                              home: place)
        if next != order { evaluationOrder = next }
        recordPlaces()
    }

    /// Stands for the end of the list as a separator's place.
    static let endOfList = UUID(uuidString: "00000000-0000-0000-0000-0000000e0d0d")!

    /// Where an empty separator stands. A Temporary section that was never placed stands at the top.
    func place(of separator: UUID) -> UUID? {
        if let place = separatorPlaces[separator] { return place }
        guard ruleSeparators.first(where: { $0.id == separator })?.automatic == .temporary else { return nil }
        return evaluationOrder?.first
    }

    /// Remembers what follows every separator that holds something, so it stays there when emptied.
    private func recordPlaces() {
        guard let order = evaluationOrder else { return }
        var places = separatorPlaces
        let sections = order.map(section)
        for (i, id) in sections.enumerated() {
            guard let id, i + 1 == order.count || sections[i + 1] != id else { continue }
            places[id] = i + 1 < order.count ? order[i + 1] : Self.endOfList
        }
        setPlaces(places)
    }

    private func setPlaces(_ places: [UUID: UUID]) {
        let known = Set(ruleSeparators.map(\.id))
        let next = places.filter { known.contains($0.key) }
        guard next != separatorPlaces else { return }
        separatorPlaces = next
        guard let data = try? JSONEncoder().encode(next) else { return }
        persist(.setting(StoreKey.separatorPlaces, String(decoding: data, as: UTF8.self)))
    }

    /// Moves rules or blocklists above `target` (to the end when nil), into the separator named, or out of every one.
    func moveInOrder(_ ids: [UUID], before target: UUID?, separator: UUID?) {
        // A rule an automatic section holds can be reordered in it, never taken out.
        let ids = ids.filter { !isHeldByState($0) || section($0) == separator }
        guard isTopToBottom, !ids.isEmpty else { return }
        rememberOrder()
        assign(ids.filter { section($0) != separator }, toSeparator: separator)
        guard let order = evaluationOrder else { return }
        evaluationOrder = EvaluationOrder.contiguous(EvaluationOrder.moving(Set(ids), before: target, in: order), section: section)
        recordPlaces()
        forgetIfUnchanged()
    }

    /// Moves a separator with everything in it above `target`, or an empty one's place there.
    func moveSeparatorBlock(_ separatorID: UUID, before target: UUID?) {
        guard let order = evaluationOrder else { return }
        let members = Set(order.filter { section($0) == separatorID })
        guard target.map({ !members.contains($0) }) ?? true else { return }
        rememberOrder()
        // Never into the middle of another section.
        let anchor = target.flatMap { t in section(t).flatMap { s in order.first { section($0) == s } } ?? t }
        if members.isEmpty {
            var places = separatorPlaces
            places[separatorID] = anchor ?? Self.endOfList
            setPlaces(places)
        } else {
            evaluationOrder = EvaluationOrder.moving(members, before: anchor, in: order)
            recordPlaces()
        }
        forgetIfUnchanged()
    }

    /// Before sections change: what joins one goes to its end, so the section does not move.
    func joinInOrder(_ next: [RuleSeparator]) {
        guard let order = evaluationOrder else { return }
        let byID = Dictionary(rules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let section = { (separators: [RuleSeparator], id: UUID) in
            (byID[id].map { separators.holder(for: $0) } ?? separators.holder(of: id))?.id
        }
        evaluationOrder = EvaluationOrder.joining(order, from: { section(ruleSeparators, $0) }, to: { section(next, $0) },
                                                  home: place)
    }

    /// A block made with one click or automatically must work whatever is listed already, so it goes first.
    func placeOnTop(_ rule: Rule?) {
        guard let rule, let order = evaluationOrder, section(rule.id) == nil else { return }
        evaluationOrder = EvaluationOrder.moving([rule.id], before: order.first, in: order)
    }

    /// A rule made to answer a connection goes above whatever decides that connection otherwise.
    func ensureDecides(_ rule: Rule?, for request: ConnectionRequest) {
        guard let rule, isTopToBottom, let verdict = evaluateIgnoringPause(request),
              let blocker = verdict.matchedRuleID ?? verdict.matchedBlocklistID, blocker != rule.id,
              (self.rule(id: blocker)?.action ?? .deny) != rule.action, let order = evaluationOrder else { return }
        // Only upwards: a rule that is already above the blocker did not match this connection.
        guard let own = order.firstIndex(of: rule.id), let other = order.firstIndex(of: blocker), own > other else { return }
        moveInOrder([rule.id], before: blocker, separator: section(blocker))
    }

    var canUndoOrderChange: Bool { isTopToBottom && !orderHistory.isEmpty }

    /// Puts the order and the sections back as they were before the last move.
    func undoOrderChange() {
        guard isTopToBottom, let last = orderHistory.popLast() else { return }
        restoreSeparators(last.separators)
        evaluationOrder = last.order
        setPlaces(last.places)
        reconcileOrder()
    }

    private func rememberOrder() {
        guard let order = evaluationOrder else { return }
        orderHistory = (orderHistory + [OrderSnapshot(order: order, separators: ruleSeparators, places: separatorPlaces)]).suffix(Self.orderHistoryLimit)
    }

    private func forgetIfUnchanged() {
        if orderHistory.last.map({ $0.order == evaluationOrder && $0.separators == ruleSeparators && $0.places == separatorPlaces }) == true { orderHistory.removeLast() }
    }

    private static let orderHistoryLimit = 50

    func section(_ id: UUID) -> UUID? {
        (rule(id: id).map { ruleSeparators.holder(for: $0) } ?? ruleSeparators.holder(of: id))?.id
    }

    /// Priority rules and automatic blocks must decide before whatever is already there.
    private func isPlacedAtTop(_ rule: Rule) -> Bool {
        if rule.isPriority || rule.action == .pass || rule.groupID == Scanners.groupID { return true }
        // The first temporary rule of an empty Temporary section starts that section at the top.
        guard let separator = ruleSeparators.holder(for: rule), separator.automatic == .temporary else { return false }
        return !(evaluationOrder ?? []).contains { $0 != rule.id && section($0) == separator.id }
    }

    /// Forgets where these rules were and places them as new ones: they changed which section they belong to.
    func replaceInOrder(_ ids: Set<UUID>) {
        guard isLoaded, !ids.isEmpty, let order = evaluationOrder else { return }
        evaluationOrder = EvaluationOrder.reconciled(order.filter { !ids.contains($0) }, rules: rules, blocklists: blocklists,
                                                     atTop: isPlacedAtTop, section: section, home: place)
    }

    /// Rules whose state moved them into or out of an automatic section, say by being approved.
    func rulesChangingAutomaticSection(from old: [Rule]) -> Set<UUID> {
        let offered = Set(ruleSeparators.compactMap(\.automatic))
        guard isTopToBottom, !offered.isEmpty else { return [] }
        let before = Dictionary(old.map { ($0.id, RuleSeparator.Automatic.of($0, among: offered)) }, uniquingKeysWith: { first, _ in first })
        return Set(rules.compactMap { rule in
            guard let was = before[rule.id], was != RuleSeparator.Automatic.of(rule, among: offered) else { return nil }
            return rule.id
        })
    }
}

struct OrderSnapshot {
    var order: [UUID]
    var separators: [RuleSeparator]
    var places: [UUID: UUID]
}
