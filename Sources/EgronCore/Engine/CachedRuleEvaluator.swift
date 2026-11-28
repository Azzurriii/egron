import Foundation



extension RuleEngine.Configuration {
    /// Cheap identity of a configuration: hashes rules, groups, profile and mode, but only the identity, state and size of blocklists (entries can number in the hundreds of thousands).
    public var fingerprint: Int {
        var h = Hasher()
        h.combine(rules); h.combine(groups); h.combine(appGroups); h.combine(profile); h.combine(mode); h.combine(filterEnabled)
        for list in blocklists {
            h.combine(list.id); h.combine(list.isEnabled); h.combine(list.entries.count); h.combine(list.updatedAt)
        }
        return h.finalize()
    }
}

/// The production `RuleEvaluating`: compiles a `RuleEngine` once per configuration and reuses it until the configuration changes. Thread-safe.
public final class CachedRuleEvaluator: RuleEvaluating, @unchecked Sendable {
    private let lock = NSLock()
    private var compiled: (fingerprint: Int, engine: RuleEngine)?

    public init() {}

    public func engine(for configuration: FilterConfiguration) -> RuleEngine {
        let fingerprint = configuration.fingerprint
        lock.lock()
        if let compiled, compiled.fingerprint == fingerprint { lock.unlock(); return compiled.engine }
        lock.unlock()
        let engine = RuleEngine(configuration)
        lock.lock()
        compiled = (fingerprint, engine)
        lock.unlock()
        return engine
    }

    public func evaluate(_ flow: FlowDescriptor, configuration: FilterConfiguration, now: Date) -> Verdict {
        engine(for: configuration).evaluate(flow, now: now)
    }
}
