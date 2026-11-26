import Foundation



extension RuleEngine.Configuration {
    /// A cheap identity for "the same configuration": hashes every rule, group, app group, the profile, the mode
    /// and, for blocklists, their identity, state and size (not every entry, which can be hundreds of thousands).
    public var fingerprint: Int {
        var h = Hasher()
        h.combine(rules); h.combine(groups); h.combine(appGroups); h.combine(profile); h.combine(mode); h.combine(filterEnabled)
        for list in blocklists {
            h.combine(list.id); h.combine(list.isEnabled); h.combine(list.entries.count); h.combine(list.updatedAt)
        }
        return h.finalize()
    }
}

/// The production `RuleEvaluating`: compiles a `RuleEngine` (blocklist index, active groups) once per
/// configuration and reuses it until the configuration changes. Evaluation itself is the deterministic
/// `RuleEngine.evaluate` documented in docs/RULES.md. Thread-safe.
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
