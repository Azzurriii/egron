import SwiftUI
import AppKit
import EgronCore

/// The small "Pro" tag shown next to a locked control. Shows nothing when the Pro features are available.
public struct ProBadge: View {
    @Environment(AppModel.self) private var model
    public init() {}
    public var body: some View {
        if !model.isPro {
            TagLabel("Pro", tone: .info).accessibilityLabel("Egron Pro feature")
        }
    }
}

/// The Egron Pro sheet: what the locked feature does, what Pro includes, the Buy button and the key field.
/// `RootView` presents it for `AppModel.proPrompt`; the Settings screen presents it on its own.
public struct ProUpgradeSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let feature: ProFeature?

    public init(feature: ProFeature?) { self.feature = feature }

    public var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            HStack(spacing: Theme.Spacing.m) {
                EgronMarkView(height: 30, style: Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(feature.map { "\($0.title) is part of Egron Pro" } ?? "Egron Pro").font(.title3.weight(.semibold))
                    Text("One purchase, no subscription, up to 5 Macs.").foregroundStyle(.secondary)
                }
            }
            if let feature {
                Text(feature.summary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                Text("Egron Pro adds").font(.egSectionTitle)
                ForEach(ProFeature.allCases.filter { $0 != feature }) { item in
                    Label(item.title, systemImage: "checkmark").labelStyle(ProFeatureLabelStyle())
                }
                Text("Monitoring, alerts, rules and blocking stay free.").font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            LicenseKeyForm(onActivated: { dismiss() })
            HStack {
                Button("Not Now") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Buy Egron Pro…") { NSWorkspace.shared.open(EgronStore.checkoutURL) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(Theme.Spacing.xl)
        .frame(width: 460)
    }
}

private struct ProFeatureLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            configuration.icon.foregroundStyle(Theme.accent).font(.callout.weight(.semibold)).frame(width: 16)
            configuration.title
        }
    }
}

/// The license key field with its Activate button and the result of the last attempt.
public struct LicenseKeyForm: View {
    @Environment(AppModel.self) private var model
    @State private var key = ""
    @State private var failure: String?
    var onActivated: () -> Void = {}

    public init(onActivated: @escaping () -> Void = {}) { self.onActivated = onActivated }

    public var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack(spacing: Theme.Spacing.s) {
                TextField("License key", text: $key, prompt: Text("License key"))
                    .labelsHidden()
                    .multilineTextAlignment(.leading)
                    .textFieldStyle(.roundedBorder)
                    .font(.egMonoSmall)
                    .onSubmit(activate)
                    .disabled(model.licenseBusy)
                if model.licenseBusy {
                    ProgressView().controlSize(.small)
                }
                Button("Activate", action: activate)
                    .disabled(model.licenseBusy || key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let failure {
                Text(failure).font(.callout).foregroundStyle(Theme.denied).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("The key is in your receipt email. Egron contacts Polar (api.polar.sh) only to activate and check it.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func activate() {
        guard !model.licenseBusy else { return }
        failure = nil
        let entered = key
        Task {
            do {
                try await model.activateLicense(key: entered)
                key = ""
                onActivated()
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

#Preview("Egron Pro") {
    ProUpgradeSheet(feature: .blocklists).environment(AppModel.preview)
}
