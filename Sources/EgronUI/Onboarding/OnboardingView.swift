import SwiftUI
import AppKit
import EgronCore

/// The setup assistant, shown as a sheet over the main window. `AppModel.onboardingPlan` decides which steps appear
/// and `AppModel.onboardingStep` which one is showing.
struct OnboardingView: View {
    static let size = CGSize(width: 600, height: 520)
    private static let iconSize: CGFloat = 64
    private static let textWidth: CGFloat = 460
    private static let cardWidth: CGFloat = 480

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
        Binding(get: { trackerChoice ?? model.isTrackerListBlocking }, set: { trackerChoice = $0 })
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
        case .commandLine: commandLine
        case .done: done
        }
    }

    /// Every step shares this scaffold, so the icon, title and content sit at the same place on each one.
    private func page(_ title: String, _ message: String? = nil, @ViewBuilder icon: () -> some View,
                      @ViewBuilder content: () -> some View = { EmptyView() }) -> some View {
        VStack(spacing: Theme.Spacing.l) {
            icon().frame(width: Self.iconSize, height: Self.iconSize)
            VStack(spacing: Theme.Spacing.s) {
                Text(LocalizedStringKey(title)).font(.title.weight(.semibold))
                if let message { Text(LocalizedStringKey(message)).foregroundStyle(.secondary) }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: Self.textWidth)
            content()
        }
    }

    /// The step's controls or rows, in one native grouped form of the same width on every step.
    private func card(@ViewBuilder _ rows: () -> some View) -> some View {
        Form { Section { rows() } }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .frame(width: Self.cardWidth)
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 44)).symbolRenderingMode(.hierarchical).foregroundStyle(.tint)
    }

    private func row(_ symbolName: String, _ title: String, _ detail: String? = nil) -> some View {
        Label {
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(LocalizedStringKey(title))
                if let detail { Text(LocalizedStringKey(detail)).foregroundStyle(.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbolName).foregroundStyle(.tint)
        }
        .accessibilityElement(children: .combine)
    }

    private var welcome: some View {
        page("Welcome to Egron",
             "See which apps connect where, and decide what gets through.") {
            EgronAppIcon(size: Self.iconSize)
        } content: {
            card {
                row("hand.raised", "No account and analytics")
                row("internaldrive", "Your history and rules stay on this Mac")
            }
        }
    }

    private var location: some View {
        page(isRepair ? "Move Egron to Applications again" : "Move Egron to Applications",
             "The filter only runs from the Applications folder") {
            symbol("folder.badge.gearshape")
        } content: {
            if model.movingToApplications { ProgressView().controlSize(.small) }
        }
    }

    private var filter: some View {
        page(isRepair ? "Allow the Egron filter again" : "Turn on the Egron filter",
             "macOS will ask you twice.") {
            symbol("shield.lefthalf.filled")
        } content: {
            card {
                row("1.circle", "Turn on the extension", "In System Settings, under Login Items & Extensions")
                row("2.circle", "Allow filtering", "Choose Allow when macOS asks")
                row("arrow.clockwise.circle", "Apps already online", "Filtered once they reconnect")
                LabeledContent("Status") {
                    HStack(spacing: Theme.Spacing.s) {
                        LiveDot(isLive: model.status.isLive, color: model.status.isFiltering ? Theme.allowed : Theme.attention)
                        Text(model.statusText)
                    }
                }
                .accessibilityElement(children: .combine)
                if let issue = model.filterSetupIssue {
                    LabeledContent {
                        if issue == .needsApproval { Button("Open System Settings") { openLoginItemsSettings() } }
                    } label: {
                        Text(LocalizedStringKey(issue.text)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private var modeStep: some View {
        page("Choose a starting mode", "For connections no rule covers. You can change it later.") {
            symbol("switch.2")
        } content: {
            card {
                Picker("Starting mode", selection: selectedMode) {
                    ForEach(OperatingMode.allCases) { mode in
                        VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                            let name = NSLocalizedString(mode.title, comment: "Mode name")
                            Text(mode == .silentAllow ? String(localized: "\(name) (recommended)") : name)
                            Text(LocalizedStringKey(mode.summary)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, Theme.Spacing.xs)
                        .tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            }
        }
    }

    private var trackers: some View {
        page("Known trackers", "Ad, analytics and crash reporting servers.") {
            symbol("eye.slash")
        } content: {
            card { Toggle("Block known trackers", isOn: blockTrackers) }
        }
    }

    private var basics: some View {
        page("A few basics") {
            symbol("gearshape")
        } content: {
            card {
                Toggle("Open Egron at login", isOn: model.setting(\.launchAtLogin))
                Toggle("Show menu bar icon", isOn: model.setting(\.showMenuBarIcon))
                Toggle("Play a sound for new alerts", isOn: model.setting(\.playAlertSound))
            }
        }
    }

    private var commandLine: some View {
        page("Command line tool", "Check status, explain decisions and change rules from Terminal.") {
            symbol("terminal")
        } content: {
            card { LabeledContent("/usr/local/bin/egron") { CommandLineToolInstaller() } }
        }
    }

    private var done: some View {
        page("You’re all set") {
            symbol("checkmark.seal")
        } content: {
            card {
                row("list.bullet.rectangle", "Network Monitor", "See which apps connect where")
                row("menubar.rectangle", "Menu bar", "Check the filter and what it blocked")
                row("switch.2", "Mode", "Switch anytime from the menu bar or Settings")
            }
        }
    }

    @ViewBuilder private var stepIndicator: some View {
        if let position = plan.steps.firstIndex(of: step), plan.steps.count > 2 {
            Text(String(localized: "Step \(position + 1) of \(plan.steps.count)")).font(.caption).foregroundStyle(.secondary).monospacedDigit()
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
        case .welcome, .basics, .commandLine: ("Continue", { model.advanceOnboarding() })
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
#Preview("Repair") { OnboardingView.preview(.repair, .filter, issue: .needsApproval) }

extension OnboardingView {
    /// A view of one step against the empty preview model, for previews and snapshots.
    static func preview(_ kind: OnboardingPlan.Kind, _ step: OnboardingStep, needsMove: Bool = true, offersTrackers: Bool = true,
                        offersCommandLineTool: Bool = true, issue: FilterSetupIssue? = nil) -> some View {
        let model = AppModel.preview
        model.filterSetupIssue = issue
        model.onboardingPlan = OnboardingPlan(kind: kind, needsMove: needsMove, offersTrackers: offersTrackers,
                                              offersCommandLineTool: offersCommandLineTool)
        model.onboardingStep = step
        return OnboardingView().environment(model)
    }
}
