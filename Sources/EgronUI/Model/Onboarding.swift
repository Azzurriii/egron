import Foundation

/// One screen of the setup assistant, in the order they are shown.
public enum OnboardingStep: String, CaseIterable, Sendable, Identifiable {
    case welcome, location, filter, mode, trackers, basics, commandLine, done

    public var id: String { rawValue }
}

/// Which steps one run of the setup assistant shows. Pure, so the order is testable without a model.
public struct OnboardingPlan: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// The first run: progress is saved, and the filter is not installed before its step.
        case firstRun
        /// Opened again from Settings.
        case reopened
        /// The filter was removed or not allowed after setup: only the location and filter steps.
        case repair
    }

    public var kind: Kind
    /// Egron runs from outside /Applications, where macOS does not load the filter.
    public var needsMove: Bool
    /// The Known Trackers question is still unanswered and the app has the catalog.
    public var offersTrackers: Bool
    /// This build includes the command line tool and its background item is not enabled yet.
    public var offersCommandLineTool = false

    public var steps: [OnboardingStep] {
        OnboardingStep.allCases.filter { step in
            switch step {
            case .location: needsMove
            case .filter: true
            case .trackers: kind != .repair && offersTrackers
            case .commandLine: kind != .repair && offersCommandLineTool
            case .welcome, .mode, .basics, .done: kind != .repair
            }
        }
    }

    /// `nil` after the last step.
    public func step(after step: OnboardingStep) -> OnboardingStep? {
        steps.first { $0.order > step.order }
    }

    public func step(before step: OnboardingStep) -> OnboardingStep? {
        steps.last { $0.order < step.order }
    }

    /// Where a saved run resumes: the saved step, or the next one shown if this run skips it.
    public func resumeStep(from saved: OnboardingStep) -> OnboardingStep {
        steps.first { $0.order >= saved.order } ?? steps.last ?? .done
    }
}

extension OnboardingStep {
    var order: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}
