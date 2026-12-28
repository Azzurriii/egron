import Foundation
import EgronCore

/// The setup assistant: shown on a new install, resumed after a relaunch, reopened from Settings, and shown again
/// with only the location and filter steps when the filter is removed or not allowed after setup.
extension AppModel {
    static let onboardingFinishedValue = "finished"

    /// Called by `load()` once the Known Trackers offer is known. An install that predates setup never sees it.
    func loadOnboarding(freshInstall: Bool) async throws {
        filterWasActive = try await store.setting(StoreKey.filterWasActive) == "1"
        switch try await store.setting(StoreKey.onboarding) {
        case nil where freshInstall:
            presentOnboarding(.firstRun, at: .welcome)
        case nil:
            onboardingFinished = true
            persist(.setting(StoreKey.onboarding, Self.onboardingFinishedValue))
        case let raw?:
            if let step = OnboardingStep(rawValue: raw) { presentOnboarding(.firstRun, at: step) } else { onboardingFinished = true }
        }
    }

    /// Opens the setup assistant from Settings.
    public func showOnboarding() {
        if onboardingPlan == nil { presentOnboarding(.reopened, at: .welcome) }
        windowOpener?()
    }

    public func advanceOnboarding() {
        guard let plan = onboardingPlan else { return }
        if let next = plan.step(after: onboardingStep) { setOnboardingStep(next) } else { closeOnboarding() }
    }

    public func onboardingBack() {
        guard let previous = onboardingPlan?.step(before: onboardingStep) else { return }
        setOnboardingStep(previous)
    }

    /// Skip and Finish. Skipping leaves the Known Trackers question unanswered, so it is asked later as before.
    public func closeOnboarding() {
        guard let plan = onboardingPlan else { return }
        onboardingPlan = nil
        if plan.kind == .firstRun {
            onboardingFinished = true
            persist(.setting(StoreKey.onboarding, Self.onboardingFinishedValue))
        }
        activateFilter()
    }

    /// The filter step's Enable Filter: asks macOS again even if it was asked before, so a refused prompt can be
    /// answered again.
    public func enableFilter() {
        filterActivationWanted = true
        guard backendStarted, let backend else { return }
        filterActivationRequested = true
        Task { await backend.activate() }
    }

    /// Installs the filter when setup no longer holds it back, which shows macOS's prompts on a new install. Once
    /// per launch.
    func activateFilter() {
        filterActivationWanted = true
        guard backendStarted, !filterActivationRequested, let backend else { return }
        filterActivationRequested = true
        Task { await backend.activate() }
    }

    /// Sets the mode of the active profile, so switching back to it keeps the choice.
    public func chooseStartingMode(_ newMode: OperatingMode) {
        if var profile = activeProfile, profile.mode != newMode {
            profile.mode = newMode
            updateProfile(profile)
        }
        if mode != newMode { setMode(newMode) }
    }

    /// The mode step's Continue. `choice` is `nil` when the user kept the preselection: a first run then starts in
    /// Silent Allow, and any other run changes nothing.
    public func answerModeStep(_ choice: OperatingMode?) {
        if let newMode = choice ?? (onboardingPlan?.kind == .firstRun ? .silentAllow : nil) { chooseStartingMode(newMode) }
    }

    /// The trackers step's Continue. `choice` is `nil` when the user kept the preselection (off until answered): an
    /// unanswered offer is then declined, and an answered one is left as it is.
    public func answerTrackerStep(_ choice: Bool?) {
        if let block = choice ?? (trackerListOfferPending ? false : nil) { chooseTrackerBlocking(block) }
    }

    /// Answers the Known Trackers question, or changes the answer when it was given before.
    public func chooseTrackerBlocking(_ block: Bool) {
        if trackerListOfferPending {
            if block { acceptTrackerListOffer() } else { declineTrackerListOffer() }
        } else {
            setTrackerListEnabled(block)
        }
    }

    /// Puts Egron into /Applications and opens it from there; this copy quits. The new one resumes setup at the
    /// filter step.
    public func moveToApplications() {
        guard !movingToApplications else { return }
        movingToApplications = true
        let location = appLocation
        Task {
            defer { movingToApplications = false }
            do {
                let url = try await Task.detached(priority: .userInitiated) { try location.moveToApplications() }.value
                if onboardingPlan?.kind == .firstRun { persist(.setting(StoreKey.onboarding, OnboardingStep.filter.rawValue)) }
                await flushPersistence()
                try await location.relaunch(at: url)
            } catch {
                fail(String(localized: "Couldn’t move Egron to Applications"), error.localizedText)
            }
        }
    }

    /// The first run installs the filter only once its step has explained macOS's prompts.
    var holdsFilterActivation: Bool {
        onboardingPlan?.kind == .firstRun && onboardingStep.order <= OnboardingStep.filter.order
    }

    func presentOnboarding(_ kind: OnboardingPlan.Kind, at step: OnboardingStep) {
        let plan = OnboardingPlan(kind: kind, needsMove: appLocation.needsMove, offersTrackers: !trackerCatalog.isEmpty,
                                  offersCommandLineTool: CommandLineToolInstaller.isOffered)
        onboardingPlan = plan
        setOnboardingStep(plan.resumeStep(from: step))
    }

    func setOnboardingStep(_ step: OnboardingStep) {
        onboardingStep = step
        guard let plan = onboardingPlan else { return }
        if plan.kind == .firstRun { persist(.setting(StoreKey.onboarding, step.rawValue)) }
        // Past the filter step the filter is installed, whatever was answered there.
        if step.order > OnboardingStep.filter.order { activateFilter() }
    }

    /// The filter step moves on by itself once the filter runs.
    func filterBecameActive() {
        if !filterWasActive {
            filterWasActive = true
            persist(.setting(StoreKey.filterWasActive, "1"))
        }
        if onboardingPlan != nil && onboardingStep == .filter { advanceOnboarding() }
    }

    /// After setup, a filter that was active and is then removed or refused brings back the location and filter
    /// steps, once until it is active again, unless protection was turned off on purpose. A filter that was never
    /// allowed does not (skipping setup must stay skipped), and neither does running from outside /Applications: a
    /// development build runs from its build folder on every launch.
    func filterSetupIssueChanged(_ issue: FilterSetupIssue?) {
        filterSetupIssue = issue
        if issue == nil && status == .active { filterBecameActive() }
        guard issue == .needsApproval || issue == .filterNotAllowed, filterWasActive, onboardingFinished, onboardingPlan == nil,
              filterEnabled else { return }
        filterWasActive = false
        persist(.setting(StoreKey.filterWasActive, ""))
        presentOnboarding(.repair, at: .location)
        windowOpener?()
    }
}
