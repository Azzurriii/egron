import SwiftUI
import AppKit
import EgronCore

/// The setup assistant, shown as a sheet over the main window. `AppModel.onboardingPlan` decides which steps appear
/// and `AppModel.onboardingStep` which one is showing.
struct OnboardingView: View {
    static let size = CGSize(width: 600, height: 520)

    @Environment(AppModel.self) private var model
    /// `nil` until the user picks, so the preselection follows the model until then.
    @State private var modeChoice: OperatingMode?
    @State private var trackerChoice: Bool?

    private var plan: OnboardingPlan { model.onboardingPlan ?? OnboardingPlan(kind: .reopened, needsMove: false, offersTrackers: false) }
    private var step: OnboardingStep { model.onboardingStep }
    private var isRepair: Bool { plan.kind == .repair }
    private var isLast: Bool { plan.step(after: step) == nil }
    private var filterIsActive: Bool { model.status == .active }

    private var selectedMode: Binding<OperatingMode> {
        Binding(get: { modeChoice ?? (plan.kind == .firstRun ? .silentAllow : model.mode) }, set: { modeChoice = $0 })
    }

    private var blockTrackers: Binding<Bool> {
        Binding(get: { trackerChoice ?? (model.trackerListOfferPending ? true : model.isTrackerListBlocking) }, set: { trackerChoice = $0 })
    }

    var body: some View {
        VStack(spacing: 0) {
            content
                .padding(.horizontal, Theme.Spacing.xxl)
                .padding(.top, Theme.Spacing.xxl)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .overlay(alignment: .topTrailing) { stepIndicator }
            Divider()
            bottomBar
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    // MARK: - Steps

    @ViewBuilder private var content: some View {
        switch step {
        case .welcome: welcome
        case .location: location
        case .filter: filter
        case .mode: modeStep
        case .trackers: trackers
        case .basics: basics
        case .done: done
        }
    }

    private func header(_ title: String, body: String? = nil, @ViewBuilder icon: () -> some View) -> some View {
        VStack(spacing: Theme.Spacing.m) {
            icon()
            Text(title).font(.title.weight(.semibold)).multilineTextAlignment(.center)
            if let body {
                Text(body).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 44)).symbolRenderingMode(.hierarchical).foregroundStyle(.tint).frame(height: 56)
    }

    private var welcome: some View {
        VStack(spacing: Theme.Spacing.xl) {
            header("Welcome to Egron",
                   body: "Egron is an application firewall for your Mac. It shows which apps connect to which servers, and lets you allow or deny each connection.") {
                EgronAppIcon(size: 72)
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                privacyRow("hand.raised", "No account, no analytics and no Egron server.")
                privacyRow("internaldrive", "Connection history and rules are stored only on this Mac.")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func privacyRow(_ symbolName: String, _ text: String) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            Image(systemName: symbolName).foregroundStyle(.secondary).frame(width: 20)
            Text(text)
        }
        .accessibilityElement(children: .combine)
    }

    private var location: some View {
        VStack(spacing: Theme.Spacing.xl) {
            header(isRepair ? "Move Egron to Applications again" : "Move Egron to Applications",
                   body: "macOS loads the Egron filter only from the Applications folder, and Egron is running from somewhere else. Egron moves itself there and opens again from the new location.") {
                symbol("folder.badge.gearshape")
            }
            if model.movingToApplications { ProgressView().controlSize(.small) }
        }
    }

    private var filter: some View {
        VStack(spacing: Theme.Spacing.xl) {
            header(isRepair ? "Allow the Egron filter again" : "Turn on the Egron filter",
                   body: "When you choose Enable Filter, macOS shows two prompts.") {
                symbol("shield.lefthalf.filled")
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                numbered(1, "macOS says a system extension was blocked. Open System Settings, go to Login Items & Extensions, and turn on Egron under Network Extensions.")
                numbered(2, "macOS asks whether Egron may filter network content. Choose Allow.")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: Theme.Spacing.xs) {
                HStack(spacing: Theme.Spacing.s) {
                    LiveDot(isLive: model.status.isLive, color: model.status.isFiltering ? Theme.allowed : Theme.attention)
                    Text(model.status.text)
                }
                if let issue = model.filterSetupIssue {
                    Text(issue.text).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                if model.filterSetupIssue == .needsApproval {
                    Button("Open System Settings") { openLoginItemsSettings() }
                        .padding(.top, Theme.Spacing.xs)
                }
            }
            .accessibilityElement(children: .contain)
        }
    }

    private func numbered(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
            Text("\(number).").monospacedDigit().foregroundStyle(.secondary).frame(width: 20, alignment: .trailing)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var modeStep: some View {
        VStack(spacing: Theme.Spacing.xl) {
            header("Choose a starting mode",
                   body: "This decides what happens to a connection that no rule covers. You can change it later.") {
                symbol("switch.2")
            }
            Picker("Starting mode", selection: selectedMode) {
                ForEach(OperatingMode.allCases) { mode in
                    VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                        Text(mode == .silentAllow ? "\(mode.title) (recommended)" : mode.title)
                        Text(mode.summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, Theme.Spacing.xxs)
                    .tag(mode)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var trackers: some View {
        VStack(spacing: Theme.Spacing.xl) {
            header("Block known trackers",
                   body: "Egron includes a list of known analytics, advertising and crash reporting servers. Sign-in, update, payment and AI services are never on it. You can turn it off later in Blocklists.") {
                symbol("eye.slash")
            }
            Toggle("Block known trackers", isOn: blockTrackers)
        }
    }

    private var basics: some View {
        VStack(spacing: Theme.Spacing.l) {
            header("A few basics") { symbol("gearshape") }
            Form {
                Toggle("Open Egron at login", isOn: model.setting(\.launchAtLogin))
                Toggle("Show menu bar icon", isOn: model.setting(\.showMenuBarIcon))
                Toggle("Play a sound for new alerts", isOn: model.setting(\.playAlertSound))
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .frame(maxHeight: 170)
        }
    }

    private var done: some View {
        VStack(spacing: Theme.Spacing.xl) {
            header("You’re all set") { symbol("checkmark.seal") }
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                tourRow("list.bullet.rectangle", "Network Monitor", "Every connection your apps make, and whether it was allowed or denied.")
                tourRow("menubar.rectangle", "Menu bar", "See the filter status and recent denials, and switch mode.")
                tourRow("switch.2", "Mode", "Change it from the menu bar, or in Settings under Protection.")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func tourRow(_ symbolName: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: Theme.Spacing.m) {
            Image(systemName: symbolName).font(.title2).foregroundStyle(.tint).frame(width: 32)
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var stepIndicator: some View {
        if let position = plan.steps.firstIndex(of: step), plan.steps.count > 2 {
            Text("Step \(position + 1) of \(plan.steps.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                .padding(Theme.Spacing.l)
        }
    }

    // MARK: - Bottom bar

    private var bottomBar: some View {
        HStack(spacing: Theme.Spacing.m) {
            if !isLast {
                Button(isRepair ? "Not Now" : "Skip Setup") { model.closeOnboarding() }
                    .disabled(model.movingToApplications)
            }
            Spacer()
            if plan.step(before: step) != nil {
                Button("Back") { model.onboardingBack() }.disabled(model.movingToApplications)
            }
            if let secondary { Button(secondary.title, action: secondary.action).disabled(model.movingToApplications) }
            Button(primary.title, action: primary.action)
                .glassButton(prominent: true)
                .keyboardShortcut(.defaultAction)
                .disabled(model.movingToApplications)
        }
        .padding(Theme.Spacing.l)
    }

    private typealias Action = (title: String, action: () -> Void)

    private var primary: Action {
        switch step {
        case .welcome, .basics: ("Continue", { model.advanceOnboarding() })
        case .location:
            (model.appLocation.installedCopy != nil ? "Open Egron in Applications" : "Move to Applications", { model.moveToApplications() })
        case .filter:
            filterIsActive ? ("Continue", { model.advanceOnboarding() }) : ("Enable Filter", { model.enableFilter() })
        case .mode: ("Continue", { model.answerModeStep(modeChoice); model.advanceOnboarding() })
        case .trackers: ("Continue", { model.answerTrackerStep(trackerChoice); model.advanceOnboarding() })
        case .done: ("Start Using Egron", { model.navigate(to: .networkMonitor); model.closeOnboarding() })
        }
    }

    private var secondary: Action? {
        switch step {
        case .location: ("Continue Without Moving", { model.advanceOnboarding() })
        case .filter where !filterIsActive: ("Continue Without Filter", { model.advanceOnboarding() })
        default: nil
        }
    }

    private func openLoginItemsSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") { NSWorkspace.shared.open(url) }
    }
}

#Preview("Welcome") { OnboardingView.preview(.firstRun, .welcome) }
#Preview("Filter") { OnboardingView.preview(.firstRun, .filter) }
#Preview("Mode") { OnboardingView.preview(.firstRun, .mode) }
#Preview("Basics") { OnboardingView.preview(.firstRun, .basics) }
#Preview("Repair") { OnboardingView.preview(.repair, .filter) }

extension OnboardingView {
    /// A view of one step against the empty preview model, for previews and snapshots.
    static func preview(_ kind: OnboardingPlan.Kind, _ step: OnboardingStep, needsMove: Bool = true, offersTrackers: Bool = true) -> some View {
        let model = AppModel.preview
        model.onboardingPlan = OnboardingPlan(kind: kind, needsMove: needsMove, offersTrackers: offersTrackers)
        model.onboardingStep = step
        return OnboardingView().environment(model)
    }
}
