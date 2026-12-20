import Foundation
import Testing
import EgronCore
@testable import EgronUI

/// A backend whose status and setup issues the test drives, and which counts activation requests. Like the real one,
/// it answers an activation with `answer` when set (an unapproved extension reports `.needsApproval`).
private final class SetupBackend: FilterBackend, @unchecked Sendable {
    let id = "setup"
    let statusStream: AsyncStream<FilterStatus>
    let connectionEvents = AsyncStream.makeStream(of: ConnectionEvent.self).stream
    let trafficSamples = AsyncStream.makeStream(of: TrafficSampleEvent.self).stream
    let pendingAlerts = AsyncStream.makeStream(of: PendingAlert.self).stream
    let setupIssues: AsyncStream<FilterSetupIssue?>
    private let status: AsyncStream<FilterStatus>.Continuation
    private let issues: AsyncStream<FilterSetupIssue?>.Continuation
    private let lock = NSLock()
    private var _activations = 0
    nonisolated(unsafe) var answer: FilterSetupIssue?

    init() {
        (statusStream, status) = AsyncStream.makeStream()
        (setupIssues, issues) = AsyncStream.makeStream()
    }

    var activations: Int { lock.withLock { _activations } }
    func send(_ s: FilterStatus) { status.yield(s) }
    func send(_ i: FilterSetupIssue?) { issues.yield(i) }

    func start() async {}
    func stop() async {}
    func activate() async {
        lock.withLock { _activations += 1 }
        if let answer { send(answer); send(.monitoringOnly) }
    }
    func apply(configuration: FilterConfiguration) async {}
    func setEnabled(_ enabled: Bool) async {}
    func resolve(alert: PendingAlert, decision: AlertDecision) async {}
}

private final class FakeAppLocation: AppLocating, @unchecked Sendable {
    var needsMove = false
    var installedCopy: URL?
    nonisolated private let lock = NSLock()
    nonisolated(unsafe) private var _moves = 0
    private var _relaunched: URL?
    var moves: Int { lock.withLock { _moves } }
    var relaunched: URL? { lock.withLock { _relaunched } }
    nonisolated func moveToApplications() throws -> URL {
        lock.withLock { _moves += 1 }
        return URL(fileURLWithPath: "/Applications/Egron.app")
    }
    func relaunch(at url: URL) async throws { lock.withLock { _relaunched = url } }
}

@MainActor
@Suite("Setup assistant") struct OnboardingTests {
    static let catalog = TrackerModelTests.catalog

    fileprivate func model(_ store: Store, backend: SetupBackend? = nil, location: FakeAppLocation = FakeAppLocation()) -> AppModel {
        let m = AppModel(store: store, backend: backend)
        m.watchesNetwork = false; m.loginItem = NoLoginItem()
        m.trackerCatalog = Self.catalog
        m.appLocation = location
        return m
    }

    /// Waits for stream values the model consumes on its own tasks.
    func settle(until condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    // MARK: - Step order

    @Test func theFirstRunShowsEveryStepInOrder() {
        let plan = OnboardingPlan(kind: .firstRun, needsMove: true, offersTrackers: true, offersCommandLineTool: true)
        #expect(plan.steps == [.welcome, .location, .filter, .mode, .trackers, .basics, .commandLine, .done])
        var walked: [OnboardingStep] = [.welcome]
        while let next = plan.step(after: walked.last!) { walked.append(next) }
        #expect(walked == plan.steps)
        #expect(plan.step(before: .welcome) == nil && plan.step(after: .done) == nil)
    }

    @Test func stepsThatDoNotApplyAreLeftOut() {
        let plan = OnboardingPlan(kind: .firstRun, needsMove: false, offersTrackers: false)
        #expect(plan.steps == [.welcome, .filter, .mode, .basics, .done])
        #expect(plan.step(after: .welcome) == .filter && plan.step(before: .filter) == .welcome)
        // A run saved at a step it no longer shows resumes at the next one.
        #expect(plan.resumeStep(from: .location) == .filter)
        #expect(plan.resumeStep(from: .trackers) == .basics)
        #expect(plan.resumeStep(from: .commandLine) == .done)
    }

    @Test func theRepairShowsOnlyLocationAndFilter() {
        #expect(OnboardingPlan(kind: .repair, needsMove: true, offersTrackers: true, offersCommandLineTool: true).steps == [.location, .filter])
        #expect(OnboardingPlan(kind: .repair, needsMove: false, offersTrackers: true).steps == [.filter])
    }

    // MARK: - First run

    @Test func aNewInstallStartsAtWelcomeAndWalksThrough() async throws {
        let store = try Store(location: .memory)
        let m = model(store)
        await m.start()
        #expect(m.onboardingPlan?.kind == .firstRun && m.onboardingStep == .welcome)
        var seen = [m.onboardingStep]
        while m.onboardingPlan != nil {
            m.advanceOnboarding()
            if m.onboardingPlan != nil { seen.append(m.onboardingStep) }
        }
        #expect(seen == [.welcome, .filter, .mode, .trackers, .basics, .done])
        await m.flushPersistence(); await m.stop()

        let again = model(store)
        await again.start()
        #expect(again.onboardingPlan == nil)
        await again.stop()
    }

    @Test func aRelaunchMidwayResumesAtTheSameStep() async throws {
        let store = try Store(location: .memory)
        let m = model(store)
        await m.start()
        m.advanceOnboarding(); m.advanceOnboarding()
        #expect(m.onboardingStep == .mode)
        await m.flushPersistence(); await m.stop()

        let again = model(store)
        await again.start()
        #expect(again.onboardingPlan?.kind == .firstRun && again.onboardingStep == .mode)
        again.onboardingBack()
        #expect(again.onboardingStep == .filter)
        await again.stop()
    }

    @Test func movingToApplicationsRelaunchesAndTheCopyResumesAtTheFilterStep() async throws {
        let store = try Store(location: .memory)
        let location = FakeAppLocation()
        location.needsMove = true
        let m = model(store, location: location)
        await m.start()
        m.advanceOnboarding()
        #expect(m.onboardingStep == .location)
        m.moveToApplications()
        await settle { location.relaunched != nil }
        #expect(location.moves == 1 && location.relaunched?.path == "/Applications/Egron.app")
        await m.stop()

        // The copy in /Applications no longer needs moving.
        let copy = model(store)
        await copy.start()
        #expect(copy.onboardingStep == .filter && copy.onboardingPlan?.needsMove == false)
        await copy.stop()
    }

    @Test func skippingFinishesSetupAndLeavesTheTrackerQuestionForLater() async throws {
        let store = try Store(location: .memory)
        let m = model(store)
        await m.start()
        m.advanceOnboarding()
        m.closeOnboarding()
        #expect(m.onboardingPlan == nil && m.trackerListOfferPending && !m.hasTrackerList)
        await m.flushPersistence(); await m.stop()

        let again = model(store)
        await again.start()
        #expect(again.onboardingPlan == nil && again.trackerListOfferPending)
        await again.stop()
    }

    @Test func theModeAndTrackerStepsApplyTheirAnswers() async throws {
        let store = try Store(location: .memory)
        let m = model(store)
        await m.start()
        m.chooseStartingMode(.silentAllow)
        #expect(m.mode == .silentAllow && m.activeProfile?.mode == .silentAllow)
        m.chooseTrackerBlocking(true)
        #expect(m.isTrackerListBlocking && !m.trackerListOfferPending)
        m.chooseTrackerBlocking(false)
        #expect(m.trackerList?.isEnabled == false)
        await m.stop()
    }

    @Test func anExistingUserNeverSeesSetup() async throws {
        let store = try await TrackerModelTests().existingUserStore()
        let backend = SetupBackend()
        backend.answer = .needsApproval
        let m = model(store, backend: backend)
        await m.start()
        // The filter is installed at launch, as before setup existed; one never allowed does not bring setup up.
        await settle { m.filterSetupIssue != nil }
        #expect(backend.activations == 1 && m.onboardingPlan == nil)
        await m.flushPersistence(); await m.stop()

        let again = model(store)
        await again.start()
        #expect(again.onboardingPlan == nil)
        await again.stop()
    }

    // MARK: - Installing the filter

    @Test func theFilterIsInstalledOnlyFromItsStep() async throws {
        let backend = SetupBackend()
        let m = model(try Store(location: .memory), backend: backend)
        await m.start()
        m.advanceOnboarding()
        #expect(m.onboardingStep == .filter)
        try await Task.sleep(for: .milliseconds(50))
        #expect(backend.activations == 0)
        m.enableFilter()
        await settle { backend.activations > 0 }
        #expect(backend.activations == 1)

        // The step moves on by itself once the filter runs, and the filter is never requested twice.
        backend.send(.active)
        await settle { m.onboardingStep != .filter }
        #expect(m.onboardingStep == .mode)
        m.closeOnboarding()
        try await Task.sleep(for: .milliseconds(20))
        #expect(backend.activations == 1)
        await m.stop()
    }

    @Test func skippingInstallsTheFilterWithoutAskingAgain() async throws {
        let backend = SetupBackend()
        backend.answer = .needsApproval
        let store = try Store(location: .memory)
        let m = model(store, backend: backend)
        await m.start()
        m.closeOnboarding()
        await settle { m.filterSetupIssue != nil }
        #expect(backend.activations == 1 && m.onboardingPlan == nil)
        await m.flushPersistence(); await m.stop()

        // Never allowed, so the next launch does not bring it back either.
        let next = SetupBackend()
        next.answer = .needsApproval
        let again = model(store, backend: next)
        await again.start()
        await settle { again.filterSetupIssue != nil }
        #expect(again.filterSetupIssue == .needsApproval && again.onboardingPlan == nil)
        await again.stop()
    }

    @Test func enableFilterAsksAgainAfterARefusal() async throws {
        let backend = SetupBackend()
        let m = model(try Store(location: .memory), backend: backend)
        await m.start()
        m.advanceOnboarding()
        backend.answer = .filterNotAllowed
        m.enableFilter()
        await settle { m.filterSetupIssue == .filterNotAllowed }
        m.enableFilter()
        await settle { backend.activations == 2 }
        #expect(backend.activations == 2 && m.onboardingStep == .filter)
        await m.stop()
    }

    // MARK: - Shown again

    @Test func aFilterRemovedAfterSetupBringsBackTheFilterStepOnce() async throws {
        let store = try await TrackerModelTests().existingUserStore()
        let backend = SetupBackend()
        let m = model(store, backend: backend)
        await m.start()
        // A normal launch passes through "installing" without asking anything.
        backend.send(.unavailable(reason: "Installing the filter extension…"))
        backend.send(.active)
        await settle { m.status == .active }
        #expect(m.onboardingPlan == nil)

        backend.send(.needsApproval)
        backend.send(.monitoringOnly)
        await settle { m.onboardingPlan != nil }
        #expect(m.onboardingPlan?.kind == .repair && m.onboardingStep == .filter)
        #expect(m.filterSetupIssue == .needsApproval)

        // Allowing it again closes it.
        backend.send(nil)
        backend.send(.active)
        await settle { m.onboardingPlan == nil }
        #expect(m.onboardingPlan == nil && m.filterSetupIssue == nil)

        // Removed again later: shown again. Not Now leaves it closed, also on the next launch.
        backend.send(.filterNotAllowed)
        backend.send(.monitoringOnly)
        await settle { m.onboardingPlan != nil }
        #expect(m.onboardingPlan?.kind == .repair)
        m.closeOnboarding()
        await m.flushPersistence(); await m.stop()

        let next = SetupBackend()
        next.answer = .filterNotAllowed
        let again = model(store, backend: next)
        await again.start()
        await settle { again.filterSetupIssue != nil }
        #expect(again.onboardingPlan == nil)
        await again.stop()
    }

    @Test func noRepairForTheLocationAloneWhileProtectionIsOffOrDuringTheFirstRun() async throws {
        let backend = SetupBackend()
        let existing = model(try await TrackerModelTests().existingUserStore(), backend: backend)
        await existing.start()
        backend.send(.active)
        await settle { existing.status == .active }
        backend.send(.notInApplications)
        await settle { existing.filterSetupIssue != nil }
        #expect(existing.onboardingPlan == nil)
        existing.setFilterEnabled(false)
        backend.send(.filterNotAllowed)
        await settle { existing.filterSetupIssue == .filterNotAllowed }
        #expect(existing.onboardingPlan == nil)
        await existing.stop()

        let newBackend = SetupBackend()
        let fresh = model(try Store(location: .memory), backend: newBackend)
        await fresh.start()
        fresh.advanceOnboarding()
        newBackend.send(.needsApproval)
        await settle { fresh.filterSetupIssue != nil }
        #expect(fresh.onboardingPlan?.kind == .firstRun && fresh.onboardingStep == .filter)
        await fresh.stop()
    }

    @Test func aReopenedRunChangesNothingThatWasNotTouched() async throws {
        let m = model(try Store(location: .memory))
        await m.start()
        m.chooseTrackerBlocking(true)
        let profile = try #require(m.activeProfile)
        m.setBlocklist(TrackerCatalog.listID, enabled: false, in: profile.id)
        m.setMode(.silentDeny)
        m.closeOnboarding()
        m.showOnboarding()
        m.answerModeStep(nil)
        m.answerTrackerStep(nil)
        #expect(m.mode == .silentDeny && m.activeProfile?.mode == .alert)
        #expect(m.trackerList?.isEnabled == true)
        m.answerModeStep(.alert)
        #expect(m.mode == .alert)
        await m.stop()

        // On a first run the preselection is the answer: Silent Allow, and Known Trackers off.
        let fresh = model(try Store(location: .memory))
        await fresh.start()
        fresh.answerModeStep(nil)
        fresh.answerTrackerStep(nil)
        #expect(fresh.mode == .silentAllow && !fresh.hasTrackerList && !fresh.trackerListOfferPending)
        await fresh.stop()
    }

    @Test func reopeningFromSettingsDoesNotChangeSavedProgress() async throws {
        let store = try await TrackerModelTests().existingUserStore()
        let m = model(store)
        await m.start()
        m.showOnboarding()
        #expect(m.onboardingPlan?.kind == .reopened && m.onboardingStep == .welcome)
        m.advanceOnboarding()
        await m.flushPersistence(); await m.stop()

        let again = model(store)
        await again.start()
        #expect(again.onboardingPlan == nil)
        await again.stop()
    }
}
