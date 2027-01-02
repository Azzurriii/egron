import Foundation

public typealias FlowDescriptor = ConnectionRequest

/// Rules, groups, blocklists, profile, mode and enabled flag (alias of `RuleEngine.Configuration`).
public typealias FilterConfiguration = RuleEngine.Configuration

/// Decides a flow. Implementations must be deterministic and free of side effects (see docs/RULES.md).
public protocol RuleEvaluating: Sendable {
    func engine(for configuration: FilterConfiguration) -> RuleEngine
    func evaluate(_ flow: FlowDescriptor, configuration: FilterConfiguration, now: Date) -> Verdict
    /// Decides many flows against one configuration, in order, each at its own time. Implementations that prepare
    /// the configuration (`CachedRuleEvaluator`) do it once here instead of once per flow.
    func evaluate(_ flows: [FlowDescriptor], configuration: FilterConfiguration, at times: [Date]) -> [Verdict]
}

extension RuleEvaluating {
    public func engine(for configuration: FilterConfiguration) -> RuleEngine { RuleEngine(configuration, countryOf: nil) }
    public func evaluate(_ flows: [FlowDescriptor], configuration: FilterConfiguration, at times: [Date]) -> [Verdict] {
        zip(flows, times).map { evaluate($0, configuration: configuration, now: $1) }
    }
}

/// Evaluates with `RuleEngine`, rebuilding it on every call. See `CachedRuleEvaluator`.
public struct RuleEngineEvaluator: RuleEvaluating {
    let countryOf: CountryLookup?
    public func engine(for configuration: FilterConfiguration) -> RuleEngine { RuleEngine(configuration, countryOf: countryOf) }
    public init(countryOf: CountryLookup? = nil) { self.countryOf = countryOf }
    public func evaluate(_ flow: FlowDescriptor, configuration: FilterConfiguration, now: Date) -> Verdict {
        RuleEngine(configuration, countryOf: countryOf).evaluate(flow, now: now)
    }
}

public struct TrafficSampleEvent: Sendable, Hashable {
    public var app: AppIdentity
    public var at: Date
    public var bytesIn: UInt64
    public var bytesOut: UInt64
    public init(app: AppIdentity, at: Date, bytesIn: UInt64, bytesOut: UInt64) {
        self.app = app; self.at = at; self.bytesIn = bytesIn; self.bytesOut = bytesOut
    }
}

/// The seam between the UI/model layer and whatever sees (and possibly filters) network traffic.
///
/// * The four streams are single-consumer: `AppModel` iterates each once, from `start()`. They must not finish while the backend runs and must tolerate a slow consumer.
/// * `statusStream` yields the current status on subscription, then on every change. Never report `.active` unless connections are really being allowed or denied.
/// * `connectionEvents` reports every decided flow, byte deltas and closes. Deltas update the flow record only; history and rates come from `trafficSamples`.
/// * `pendingAlerts` yields an alert when, in Alert mode, no rule decides a connection. It is held until `resolve(alert:decision:)` or `ConnectionEvent.alertWithdrawn`.
/// * The backend never persists anything; the model owns the `Store`.
public protocol FilterBackend: Sendable {
    var id: String { get }
    var statusStream: AsyncStream<FilterStatus> { get }
    var connectionEvents: AsyncStream<ConnectionEvent> { get }
    var trafficSamples: AsyncStream<TrafficSampleEvent> { get }
    var pendingAlerts: AsyncStream<PendingAlert> { get }

    /// Begins producing events. Idempotent. Does not ask macOS for anything: see `activate()`.
    func start() async
    /// Asks macOS to install and run the filter, which shows its prompts. Asking again retries what was refused.
    func activate() async
    /// Problems only the user can fix (`nil` once none is known), for backends that install the filter extension.
    var setupIssues: AsyncStream<FilterSetupIssue?> { get }
    func stop() async
    /// Pushes the current configuration. Called after every change; swap the evaluator atomically.
    func apply(configuration: FilterConfiguration) async
    /// Turns filtering on or off. Reflect the outcome through `statusStream`.
    func setEnabled(_ enabled: Bool) async
    /// Answers a pending alert. The model has already created and applied any rule the decision implies.
    func resolve(alert: PendingAlert, decision: AlertDecision) async
    /// Turns the encrypted DNS proxy on with this configuration, or off with `nil`. Called after every change.
    func apply(encryptedDNS: EncryptedDNSConfiguration?) async
    /// What the backend knows about encrypted DNS: problems turning it on, and how lookups through the server go.
    var encryptedDNSStatus: AsyncStream<EncryptedDNSStatus> { get }
}

extension FilterBackend {
    /// Backends that install nothing have nothing to ask for.
    public func activate() async {}
    public var setupIssues: AsyncStream<FilterSetupIssue?> { AsyncStream { $0.finish() } }
    /// Backends without a DNS proxy cannot encrypt DNS.
    public func apply(encryptedDNS: EncryptedDNSConfiguration?) async {}
    public var encryptedDNSStatus: AsyncStream<EncryptedDNSStatus> {
        AsyncStream { $0.yield(.unavailable("Encrypted DNS needs the filter extension")) }
    }
}

/// Connections waiting for an answer. Implementations must be `@Observable` and main-actor isolated.
@MainActor
public protocol AlertQueueing: AnyObject {
    /// Oldest first.
    var alerts: [PendingAlert] { get }
    var currentIndex: Int { get }
    /// Adds an alert, folding it into a queued one with the same `dedupeKey` (`attemptCount` increases).
    func enqueue(_ alert: PendingAlert)
    /// Removes `alert` and returns every alert answered by that decision: itself plus folded duplicates.
    func resolve(_ alert: PendingAlert) -> [PendingAlert]
    /// The backend released the held connection itself; only that alert leaves the queue, folded ones keep waiting.
    func withdraw(id: UUID)
    func showNext()
    func showPrevious()
}
