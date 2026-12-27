import SwiftUI
import EgronCore

/// Settings › Protection › Encrypted DNS.
struct EncryptedDNSSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let dns = model.settings.encryptedDNS
        Section {
            Toggle("Encrypt DNS lookups", isOn: model.setting(\.encryptedDNS.enabled))
            Group {
                Picker("Server", selection: providerBinding) {
                    ForEach(EncryptedDNSProvider.allCases) { Text(LocalizedStringKey($0.title)).tag($0) }
                }
                Picker("Protocol", selection: model.setting(\.encryptedDNS.transport)) {
                    ForEach(dns.provider.transports) { Text(LocalizedStringKey($0.title)).tag($0) }
                }
                serverFields(dns)
                Picker("When the server can’t be reached", selection: model.setting(\.encryptedDNS.fallback)) {
                    ForEach(EncryptedDNSFallback.allCases) { Text(LocalizedStringKey($0.title)).tag($0) }
                }
            }
            .disabled(!dns.enabled)
            if dns.enabled {
                LabeledContent("Status") { statusText }
                networkDNSRow
            }
        } header: {
            Text("Encrypted DNS")
        }
    }

    /// Picking a server that does not offer the current protocol switches to DNS over HTTPS.
    private var providerBinding: Binding<EncryptedDNSProvider> {
        Binding {
            model.settings.encryptedDNS.provider
        } set: { provider in
            model.updateSettings {
                $0.encryptedDNS.provider = provider
                if !provider.transports.contains($0.encryptedDNS.transport) { $0.encryptedDNS.transport = .https }
            }
        }
    }

    @ViewBuilder private func serverFields(_ dns: EncryptedDNSSettings) -> some View {
        switch dns.provider {
        case .nextDNS:
            CommittedTextField("Configuration ID", value: dns.nextDNSProfile, prompt: "abc123", allowsEmpty: true) { id in
                model.updateSettings { $0.encryptedDNS.nextDNSProfile = id }
            }
        case .custom:
            if dns.transport == .https {
                CommittedTextField("Server URL", value: dns.customURL, prompt: "https://dns.example.com/dns-query", allowsEmpty: true) { url in
                    model.updateSettings { $0.encryptedDNS.customURL = url }
                }
            } else {
                CommittedTextField("Server name", value: dns.customServerName, prompt: "dns.example.com", allowsEmpty: true) { name in
                    model.updateSettings { $0.encryptedDNS.customServerName = name }
                }
            }
            CommittedTextField("Server addresses", value: dns.customAddresses.joined(separator: ", "), prompt: "9.9.9.9, 2620:fe::fe",
                               allowsEmpty: true) { text in
                let addresses = text.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
                model.updateSettings { $0.encryptedDNS.customAddresses = addresses }
            }
        default:
            EmptyView()
        }
    }

    private var statusText: some View {
        let status = model.encryptedDNSStatus
        let color: Color = switch status {
        case .encrypted: Theme.allowed
        case .failing, .unavailable: Theme.denied
        default: .secondary
        }
        let text: String
        switch status {
        case .failing(let reason): text = String(localized: "Failing: \(NSLocalizedString(reason, comment: "DNS failure"))")
        case .unavailable(let reason): text = String(localized: "Unavailable: \(NSLocalizedString(reason, comment: "DNS unavailable"))")
        default: text = NSLocalizedString(status.text, comment: "Encrypted DNS status")
        }
        return Text(text).foregroundStyle(color).lineLimit(2).multilineTextAlignment(.trailing)
    }

    @ViewBuilder private var networkDNSRow: some View {
        if let until = model.networkDNSUntil, until > Date() {
            LabeledContent {
                Button("Encrypt Again") { model.encryptAgain() }
            } label: {
                Text("Using the network’s DNS")
                Text(timerInterval: Date()...until, countsDown: true)
            }
        } else {
            LabeledContent("Network sign-in pages") {
                Button("Use Network DNS for 5 Minutes") { model.useNetworkDNS() }
            }
        }
    }
}
