import Foundation
import EgronCore

/// Encrypted DNS: the filter extension's DNS proxy sends every lookup to the server chosen in Settings.
extension AppModel {
    /// What the DNS proxy should apply now; `nil` while encrypted DNS is off or its settings are incomplete.
    public var encryptedDNSConfiguration: EncryptedDNSConfiguration? {
        let chosen = settings.encryptedDNS
        guard chosen.enabled, case .success(let upstream) = chosen.upstream() else { return nil }
        return encryptedDNSConfiguration(upstream: upstream)
    }

    private func encryptedDNSConfiguration(upstream: DNSUpstream) -> EncryptedDNSConfiguration {
        let exceptions = Array((activeProfile?.dnsExceptions ?? []).map(DomainName.normalize).filter(DomainName.isValid)
            .prefix(EncryptedDNSConfiguration.maxExceptions))
        return EncryptedDNSConfiguration(upstream: upstream, fallback: settings.encryptedDNS.fallback, exceptions: exceptions,
                                         networkDNSUntil: networkDNSUntil)
    }

    /// The status to show: settings problems first, then what the DNS proxy reported.
    public var encryptedDNSStatus: EncryptedDNSStatus {
        let chosen = settings.encryptedDNS
        guard chosen.enabled else { return .off }
        if case .failure(let error) = chosen.upstream() { return .unavailable(error.localizedText) }
        guard backend != nil else { return .unavailable(String(localized: "Needs the filter extension, which this build does not have")) }
        if let until = networkDNSUntil, until > clock() { return .usingNetworkDNS(until: until) }
        return reportedEncryptedDNS
    }

    /// Sends lookups to the network's DNS server for a while, to sign in to hotel and airport Wi-Fi. The extension
    /// goes back to encrypting on time by itself.
    public func useNetworkDNS(for duration: TimeInterval = 300) {
        let until = clock().addingTimeInterval(duration)
        networkDNSUntil = until
        networkDNSExpiry?.cancel()
        networkDNSExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled, let self, self.networkDNSUntil == until else { return }
            self.encryptAgain()
        }
        pushEncryptedDNS()
    }

    public func encryptAgain() {
        networkDNSExpiry?.cancel()
        networkDNSExpiry = nil
        guard networkDNSUntil != nil else { return }
        networkDNSUntil = nil
        pushEncryptedDNS()
    }

    /// Sends the encrypted DNS configuration to the backend when it changed.
    func pushEncryptedDNS() {
        guard databaseError == nil, let backend else { return }
        var config = encryptedDNSConfiguration
        if config == nil, settings.encryptedDNS.enabled {
            // Settings being edited keep the server in use: turning the proxy off would send lookups out unencrypted.
            guard let inUse = pushedEncryptedDNS??.upstream else { return }
            config = encryptedDNSConfiguration(upstream: inUse)
        }
        guard pushedEncryptedDNS != .some(config) else { return }
        // A new server has not answered yet.
        if pushedEncryptedDNS??.upstream != config?.upstream { reportedEncryptedDNS = .starting }
        pushedEncryptedDNS = .some(config)
        // In order: separate tasks could reach the backend out of order and leave it with an older configuration.
        let previous = encryptedDNSPush
        encryptedDNSPush = Task.detached {
            await previous?.value
            await backend.apply(encryptedDNS: config)
        }
    }
}
