import AppKit
import EgronCore

/// What an analyzer said about a finding's capture.
public struct Handoff: Equatable, Sendable {
    public var capture: URL
    /// nil while no analyzer is chosen or it is still running.
    public var report: Detonation.Report?
    public var isRunning = false
}

extension AppModel {
    /// Saves the flows behind a finding and, with an analyzer chosen, runs it on them.
    public func handOff(_ alert: SecurityAlert) async {
        guard let folder = detonationFolder, handoffs[alert.id]?.isRunning != true else { return }
        let capture: URL
        do {
            guard let written = try Detonation.capture(alert, connections: connections, in: folder) else {
                fail("Nothing to capture", "No recorded connection leads to \(alert.entity).")
                return
            }
            capture = written
        } catch {
            fail("Couldn’t write the capture", error.localizedDescription)
            return
        }
        let analyzer = settings.detonationAnalyzerPath
        // An app is opened with the file and has no output to wait for; a command-line tool is run and read.
        let isTool = !analyzer.isEmpty && captureApp == nil
        handoffs[alert.id] = Handoff(capture: capture, isRunning: isTool)
        auditLog?.append("capture", "\(alert.id) \(capture.lastPathComponent)")
        if captureApp != nil { openCaptures([capture]) }
        guard isTool else { return }
        let report = await Detonation.analyze(with: analyzer, capture: capture)
        handoffs[alert.id] = Handoff(capture: capture, report: report)
        auditLog?.append("analyzed", "\(alert.id) exit \(report.exitCode.map(String.init) ?? "none")")
    }

    /// The chosen program for captures, when it is an app.
    var captureApp: URL? {
        let url = URL(fileURLWithPath: settings.detonationAnalyzerPath)
        return settings.detonationAnalyzerPath.hasPrefix("/") && url.pathExtension == "app" ? url : nil
    }

    /// Opens capture files in the chosen app, or in the Mac's default one when none is chosen.
    func openCaptures(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        guard let app = captureApp else {
            for url in urls { NSWorkspace.shared.open(url) }
            return
        }
        Task {
            do { _ = try await NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) }
            catch { fail("Couldn’t open the capture in \(app.deletingPathExtension().lastPathComponent)", error.localizedDescription) }
        }
    }

    /// Domains that enabled blocklists and blanket deny rules block with their subdomains, minus any an allow rule
    /// names: DNS cannot tell which app is asking.
    func sinkholeDomains() -> [String] {
        var blocked = Set<String>()
        for list in enforcedBlocklists where list.isEnabled {
            for entry in list.entries where entry.kind == .domain { blocked.insert(String(entry.value.dropFirst(2))) }
        }
        var allowed: [String] = []
        let now = clock()
        for rule in enforcedRules where rule.isEnabled && !rule.lifetime.isExpired(at: now) {
            switch (rule.action, rule.condition.server) {
            case (.allow, .domain(let name)), (.allow, .host(let name)):
                allowed.append(DomainName.normalize(name))
            case (.deny, .domain(let name)) where rule.condition == RuleCondition(server: rule.condition.server, direction: rule.condition.direction):
                blocked.insert(DomainName.normalize(name))
            default: break
            }
        }
        for name in allowed {
            // Neither the allowed name nor anything above it may be answered with the sinkhole.
            var labels = name.split(separator: ".")
            while !labels.isEmpty { blocked.remove(labels.joined(separator: ".")); labels.removeFirst() }
        }
        // The resolver's own bound; the user's names are sent first and are not counted here.
        return Array(blocked.sorted().prefix(DNSFirewallPolicy.maxBlockedSuffixes))
    }

    /// Rules or lists changed: DNS gets the new domains when it blocks them too.
    func refreshSinkholeIfNeeded() {
        guard settings.dnsProtectionEnabled, settings.dnsSinkholeBlocklists, sinkholeDomains() != sentSinkholeDomains else { return }
        refreshDNSResolver()
    }
}
