import Foundation

/// The attributes of a flow that rules are evaluated against (alias of `ConnectionRequest`).
public typealias FlowDescriptor = ConnectionRequest

/// Everything an evaluator needs to decide a flow: rules, groups, blocklists, app groups, active profile, mode,
/// and whether the filter is enabled (alias of `RuleEngine.Configuration`).
public typealias FilterConfiguration = RuleEngine.Configuration

/// Decides a flow. Implementations must be deterministic and free of side effects (see docs/RULES.md).
/// `AppModel` uses it for "what would happen?" queries; backends use it (or their own) to filter.
public protocol RuleEvaluating: Sendable {
    func evaluate(_ flow: FlowDescriptor, configuration: FilterConfiguration, now: Date) -> Verdict
}

/// Adapter that evaluates with the reference `RuleEngine` (rebuilds the engine per call; a production evaluator
/// should cache the compiled configuration).
public struct RuleEngineEvaluator: RuleEvaluating {
    public init() {}
    public func evaluate(_ flow: FlowDescriptor, configuration: FilterConfiguration, now: Date) -> Verdict {
        RuleEngine(configuration).evaluate(flow, now: now)
    }
}

/// Bytes moved by one application in a short interval. Drives the rate display and the traffic history.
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
/// There is no implementation in this repository's foundation: the app target injects one.
///
/// Contract:
/// * The four streams are **single-consumer**: `AppModel` iterates each exactly once, from `start()`. They must not
///   finish while the backend runs and must tolerate a slow consumer (use a buffering policy).
/// * `statusStream` yields the current status immediately on subscription, then on every change. Never report
///   `.active` unless connections are really being allowed or denied.
/// * `connectionEvents` reports every decided flow (allowed or denied), per-flow byte deltas and closes.
///   Flow byte deltas update the flow record only; history and rates come from `trafficSamples`.
/// * `pendingAlerts` yields a `PendingAlert` when, in Alert mode, no rule decides a connection. The connection is
///   held until `resolve(alert:decision:)`. When the backend releases it on its own, it says so with
///   `ConnectionEvent.alertWithdrawn`.
/// * The backend never persists anything; the model owns the `Store`.
public protocol FilterBackend: Sendable {
    var id: String { get }
    var statusStream: AsyncStream<FilterStatus> { get }
    var connectionEvents: AsyncStream<ConnectionEvent> { get }
    var trafficSamples: AsyncStream<TrafficSampleEvent> { get }
    var pendingAlerts: AsyncStream<PendingAlert> { get }

    /// Begins producing events. Idempotent.
    func start() async
    func stop() async
    /// Pushes the current configuration. Called after every change; swap the evaluator atomically.
    func apply(configuration: FilterConfiguration) async
    /// Turns filtering on or off. Reflect the outcome through `statusStream`.
    func setEnabled(_ enabled: Bool) async
    /// Answers a pending alert. The model has already created and applied any rule the decision implies.
    func resolve(alert: PendingAlert, decision: AlertDecision) async
}

/// The queue of connections waiting for an answer. Implementations must be `@Observable` (so SwiftUI tracks
/// `alerts` and `currentIndex`) and main-actor isolated.
@MainActor
public protocol AlertQueueing: AnyObject {
    /// Oldest first.
    var alerts: [PendingAlert] { get }
    /// Index of the alert being shown (clamped to `alerts`).
    var currentIndex: Int { get }
    /// Adds an alert; an alert with the same `dedupeKey` (app, host, port, direction, protocol) as a queued one is folded into it
    /// (increase `attemptCount`, remember the folded alert for `resolve`).
    func enqueue(_ alert: PendingAlert)
    /// Removes `alert` from the queue and returns every alert answered by that decision: `alert` itself plus any
    /// duplicates folded into it. The model resolves each of them at the backend.
    func resolve(_ alert: PendingAlert) -> [PendingAlert]
    /// The backend decided the held connection of the alert with this id itself (a rule now covers it, or nobody
    /// answered in time): only that one connection stops waiting. Alerts folded into it keep waiting.
    func withdraw(id: UUID)
    func showNext()
    func showPrevious()
}
