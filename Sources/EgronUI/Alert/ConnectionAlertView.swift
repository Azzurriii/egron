import SwiftUI
import AppKit
import EgronCore

/// The floating alert card for the current pending connection. The hosting panel is transparent and sizes itself to
/// this view, so the card draws its own glass surface. Renders nothing when no alert is pending (the controller
/// hides the panel then). Works whether or not the main window exists: everything goes through `AppModel`.
struct ConnectionAlertView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let alert = model.currentAlert {
            // `.id` gives every alert fresh scope controls and a collapsed details section.
            AlertCard(alert: alert, settings: model.settings)
                .id(alert.id)
        }
    }
}

/// One alert with its own rule-scope state.
private struct AlertCard: View {
    @Environment(AppModel.self) private var model
    let alert: PendingAlert

    @State private var serverScope: AlertDecision.ServerScope
    @State private var portScope: AlertDecision.PortScope = .one
    @State private var remember: AlertDecision.Remember
    @State private var showDetails = false
    @State private var isResolving = false
    /// ⏎ and ⌘D answer the alert only once it has been on screen for a moment, so a key the user was pressing
    /// for another app when the panel appeared cannot answer it by accident.
    @State private var keyboardArmed = false

    init(alert: PendingAlert, settings: AppSettings) {
        self.alert = alert
        let options = Self.serverScopes(for: alert)
        _serverScope = State(initialValue: options.contains(settings.defaultAlertScope) ? settings.defaultAlertScope : (options.first ?? .any))
        _remember = State(initialValue: settings.defaultAlertRemember)
    }

    // MARK: Derived

    /// The server scopes that make sense for this connection: an exact host, the base domain (only when it differs
    /// from the host and the host is a name, not an address) and any server.
    static func serverScopes(for alert: PendingAlert) -> [AlertDecision.ServerScope] {
        guard let host = alert.endpoint.host else { return [.host, .any] }
        let base = DomainName.baseDomain(of: host)
        if IPAddress(host) != nil { return [.host, .any] }
        // A bare registrable domain ("slack.com"): "domain" already covers it and its subdomains.
        return base == host ? [.domain, .any] : [.host, .domain, .any]
    }

    private var serverOptions: [(AlertDecision.ServerScope, String)] {
        Self.serverScopes(for: alert).map { scope in
            switch scope {
            case .host: (scope, alert.endpoint.displayHost)
            case .domain: (scope, alert.endpoint.host.map(DomainName.baseDomain(of:)) ?? alert.endpoint.displayHost)
            case .any: (scope, "Any server")
            }
        }
    }

    private var decision: AlertDecision {
        AlertDecision(action: .allow, serverScope: serverScope, portScope: portScope, remember: remember)
    }

    private func decision(_ action: RuleAction) -> AlertDecision {
        AlertDecision(action: action, serverScope: serverScope, portScope: portScope, remember: remember)
    }

    private var title: String {
        alert.direction == .incoming
            ? "\(alert.endpoint.displayHost) wants to connect to \(alert.app.name)"
            : "\(alert.app.name) wants to connect to \(alert.endpoint.displayHost)"
    }

    private var location: String? {
        guard model.settings.showLocations, let geo = alert.endpoint.geo else { return nil }
        return geo.longName
    }

    private var identifier: String? { alert.app.helperBundleID ?? alert.app.bundleID }

    // MARK: Body

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            subject
            detailsCard
            scopeControls
            footer
        }
        .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 20)
        .frame(width: 464)
        .floatingGlass(cornerRadius: 26)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("New connection alert")
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            EgronMarkView(height: 12)
            Text("Egron: new connection").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Spacer()
            if model.pendingAlerts.count > 1 {
                HStack(spacing: 4) {
                    Button { model.showPreviousAlert() } label: { Image(systemName: "chevron.left") }
                        .help("Previous alert").accessibilityLabel("Previous alert")
                    Text("\(model.alertIndex + 1) of \(model.pendingAlerts.count)")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary).tabularNumbers()
                        .padding(.horizontal, 4)
                    Button { model.showNextAlert() } label: { Image(systemName: "chevron.right") }
                        .help("Next alert").accessibilityLabel("Next alert")
                }
                .buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.small)
            }
        }
    }

    // MARK: Subject

    private var subject: some View {
        HStack(alignment: .top, spacing: 14) {
            AppIconTile(app: alert.app, size: 56)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: alert.direction == .incoming ? "arrow.down.left" : "arrow.up.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(alert.direction == .incoming ? Theme.incoming : Theme.outgoing)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(.background))
                        .overlay(Circle().strokeBorder(Theme.hairline.opacity(0.6)))
                        .offset(x: 5, y: 5)
                        .accessibilityHidden(true)
                }
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.title3.weight(.bold))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                Text(alert.detailLine).font(.callout).foregroundStyle(.secondary)
                if alert.attemptCount > 1 {
                    Text("Tried \(alert.attemptCount) times").font(.caption).foregroundStyle(.secondary).tabularNumbers()
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Details

    private var detailsCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(spacing: 0) {
                DetailRow("Address") { Text(alert.endpoint.ip).textSelection(.enabled).tabularNumbers() }
                if let location {
                    Divider()
                    DetailRow("Location") { Text("\(location) \(Text("(approx.)").foregroundStyle(.secondary))") }
                }
                Divider()
                DetailRow("Interface") { Text(alert.interface.displayName) }
                Divider()
                DetailRow("Signed by") { signingLabel }
                if showDetails {
                    Divider()
                    DetailRow("Path") { Text(alert.app.path).font(.egMonoSmall).textSelection(.enabled) }
                    if let identifier {
                        Divider()
                        DetailRow("Identifier") { Text(identifier).font(.egMonoSmall).textSelection(.enabled) }
                    }
                    if let pid = alert.pid {
                        Divider()
                        DetailRow("Process ID") { Text(String(pid)).textSelection(.enabled).tabularNumbers() }
                    }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 2)
            .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            Button {
                withAnimation(.snappy(duration: 0.2)) { showDetails.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(showDetails ? 90 : 0))
                    Text(showDetails ? "Hide details" : "Show details")
                }
                .font(.callout.weight(.semibold))
                .foregroundStyle(Theme.accent)
            }
            .buttonStyle(.plain)
            .accessibilityValue(showDetails ? "Expanded" : "Collapsed")
        }
    }

    private var signingLabel: some View {
        let signing = alert.app.signing
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: signing.isVerified ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                .foregroundStyle(signing.isVerified ? Theme.allowed : Theme.attention)
                .accessibilityHidden(true)
            Text(signing.summary)
        }
    }

    // MARK: Scope

    private var scopeControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScopePicker(title: "Server", options: serverOptions, selection: $serverScope)
            HStack(alignment: .top, spacing: 12) {
                ScopePicker(title: "Port", options: [(.one, String(alert.endpoint.port)), (.any, "Any")], selection: $portScope)
                ScopePicker(title: "Remember", options: AlertDecision.Remember.allCases.map { ($0, $0.title) }, selection: $remember)
            }
            Text(decision.summary(for: alert))
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Theme.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 8) {
            Button("More Options…") {
                // The alert stays pending until the rule is saved in the editor.
                model.presentNewRuleEditor(for: alert, decision: decision)
            }
            .buttonStyle(.plain)
            .font(.callout.weight(.semibold))
            .foregroundStyle(Theme.accent)
            .help("Open the full rule editor")
            Spacer()
            Button { resolve(.deny) } label: {
                Label("Deny", systemImage: "nosign").frame(minWidth: 76)
            }
            .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.large)
            .foregroundStyle(Theme.denied)
            .keyboardShortcut(keyboardArmed ? KeyboardShortcut("d", modifiers: .command) : nil)
            .help("Deny (⌘D)")
            Button { resolve(.allow) } label: {
                Label("Allow", systemImage: "checkmark").frame(minWidth: 76)
            }
            .buttonStyle(.glassProminent).buttonBorderShape(.capsule).controlSize(.large)
            .keyboardShortcut(keyboardArmed ? KeyboardShortcut.defaultAction : nil)
            .help("Allow (Return)")
        }
        .disabled(isResolving)
        .task {
            try? await Task.sleep(for: .milliseconds(700))
            keyboardArmed = true
        }
    }

    private func resolve(_ action: RuleAction) {
        guard !isResolving else { return }
        isResolving = true
        let chosen = decision(action)
        Task {
            await model.resolveAlert(alert, decision: chosen)
            isResolving = false
        }
    }
}

// MARK: - Pieces

/// "Label ........ value" row of the details card, label column left, value left aligned.
private struct DetailRow<Value: View>: View {
    let label: String
    let value: Value
    init(_ label: String, @ViewBuilder value: () -> Value) { self.label = label; self.value = value() }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).foregroundStyle(.secondary).frame(width: 84, alignment: .leading)
            value.frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.callout)
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
    }
}

/// Small caption above a native segmented control.
private struct ScopePicker<Value: Hashable>: View {
    let title: String
    let options: [(Value, String)]
    @Binding var selection: Value

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Picker(title, selection: $selection) {
                ForEach(options, id: \.0) { value, label in
                    Text(label).lineLimit(1).truncationMode(.middle).tag(value)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#Preview("Alert (no pending alert renders nothing)") { ConnectionAlertView().environment(AppModel.preview).padding(40) }
