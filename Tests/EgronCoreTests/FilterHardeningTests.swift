import Foundation
import Testing
@testable import EgronCore

@Suite("Host attribution") struct HostAttributionTests {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aNameTheSystemResolvedToThisAddressIsUsedAlone() {
        var names = HostNameCache()
        names.record(name: "api.example.com", addresses: ["203.0.113.5", "203.0.113.6"], at: Self.t0)
        let a = HostAttribution.resolve(claimed: "API.example.com.", address: "203.0.113.6", names: names, scope: "app", at: Self.t0)
        #expect(a == HostAttribution(primary: "api.example.com"))
    }

    @Test func aClaimTheSystemContradictsIsAlsoJudgedByTheAddress() {
        var names = HostNameCache()
        names.record(name: "api.example.com", addresses: ["198.51.100.1"], at: Self.t0)
        let a = HostAttribution.resolve(claimed: "api.example.com", address: "203.0.113.9", names: names, scope: "app", at: Self.t0)
        #expect(a.primary == "api.example.com")
        #expect(a.alternative == .some(nil))
    }

    @Test func aMadeUpNameIsAlsoJudgedByTheSystemsNameForTheAddress() {
        var names = HostNameCache()
        names.record(name: "tracker.example", addresses: ["203.0.113.7"], at: Self.t0)
        let a = HostAttribution.resolve(claimed: "innocent.example", address: "203.0.113.7", names: names, scope: "app", at: Self.t0)
        #expect(a.primary == "innocent.example" && a.alternative == .some("tracker.example"))

        // Judged both ways, the stricter verdict is the deny rule for the real name.
        let deny = Fx.rule(.deny, server: .host("tracker.example"))
        let engine = Fx.engine([deny], mode: .silentAllow)
        let claimed = engine.evaluate(Fx.req(host: a.primary, ip: "203.0.113.7"))
        let evidence = engine.evaluate(Fx.req(host: a.alternative ?? nil, ip: "203.0.113.7"))
        #expect(claimed.action == .allow && evidence.action == .deny)
        #expect(max(claimed.action.strictness, evidence.action.strictness) == RuleAction.deny.strictness)
    }

    @Test func aClaimNothingContradictsIsUsedAsIs() {
        // With encrypted system DNS no answer is visible; host rules must keep working.
        let a = HostAttribution.resolve(claimed: "api.example.com", address: "203.0.113.9", names: HostNameCache(), scope: "app", at: Self.t0)
        #expect(a == HostAttribution(primary: "api.example.com"))
    }

    @Test func anAppsOwnAnswersYieldToTheSystemsButAreNotJudgedByRotation() {
        var names = HostNameCache()
        // The app's own resolver got another address of a rotating answer than the system did: not a contradiction.
        names.record(name: "cdn.example", addresses: ["198.51.100.1"], at: Self.t0)
        names.record(name: "cdn.example", addresses: ["198.51.100.2"], at: Self.t0, scope: "browser")
        #expect(HostAttribution.resolve(claimed: nil, address: "198.51.100.2", names: names, scope: "browser", at: Self.t0)
                == HostAttribution(primary: "cdn.example"))
        // Its own answer naming an address the system knows by another name is judged by both.
        names.record(name: "bank.example", addresses: ["203.0.113.50"], at: Self.t0)
        names.record(name: "allowed.example", addresses: ["203.0.113.50"], at: Self.t0.addingTimeInterval(1), scope: "tool")
        let a = HostAttribution.resolve(claimed: nil, address: "203.0.113.50", names: names, scope: "tool", at: Self.t0.addingTimeInterval(2))
        #expect(a.primary == "allowed.example" && a.alternative == .some("bank.example"))
        #expect(HostAttribution.resolve(claimed: nil, address: "192.0.2.1", names: names, scope: "tool", at: Self.t0) == HostAttribution(primary: nil))
    }

    @Test func addressesOfANameAccumulateAndExpire() {
        var names = HostNameCache(capacity: 16, lifetime: 100)
        names.record(name: "rr.example", addresses: ["203.0.113.1"], at: Self.t0)
        names.record(name: "rr.example", addresses: ["203.0.113.2"], at: Self.t0.addingTimeInterval(50))
        #expect(names.addresses(of: "rr.example", at: Self.t0.addingTimeInterval(60)) == ["203.0.113.1", "203.0.113.2"])
        #expect(names.addresses(of: "rr.example", at: Self.t0.addingTimeInterval(120)) == ["203.0.113.2"])
        #expect(names.addresses(of: "rr.example", at: Self.t0, scope: "app").isEmpty)
        for i in 0..<100 { names.record(name: "h\(i).example", addresses: ["198.51.100.\(i)"], at: Self.t0.addingTimeInterval(200 + Double(i))) }
        #expect(names.addresses(of: "h99.example", at: Self.t0.addingTimeInterval(300)) == ["198.51.100.99"])
    }
}

@Suite("Compiled engine cache") struct CompiledEngineCacheTests {
    @Test func theLocalNetworkSettingIsPartOfTheFingerprint() {
        var config = FilterConfiguration(rules: [], groups: [Fx.group], allowIncomingFromLocalNetwork: true)
        let before = config.fingerprint
        config.allowIncomingFromLocalNetwork = false
        #expect(config.fingerprint != before)

        let evaluator = CachedRuleEvaluator()
        let incoming = ConnectionRequest(app: Fx.node, host: nil, ip: "192.168.1.20", port: 8080, direction: .incoming)
        var profile = Fx.profileAll
        profile.incomingDefault = .deny
        var on = FilterConfiguration(groups: [Fx.group], profile: profile, allowIncomingFromLocalNetwork: true)
        #expect(evaluator.evaluate(incoming, configuration: on, now: Fx.t0).action == .allow)
        on.allowIncomingFromLocalNetwork = false
        #expect(evaluator.evaluate(incoming, configuration: on, now: Fx.t0).action == .deny)
    }

    @Test func matchStatisticsDoNotChangeTheFingerprint() {
        var rule = Fx.rule(.allow, server: .domain("example.com"))
        let config = FilterConfiguration(rules: [rule], groups: [Fx.group])
        rule.matchCount = 40; rule.lastMatchedAt = Fx.t0
        #expect(FilterConfiguration(rules: [rule], groups: [Fx.group]).fingerprint == config.fingerprint)
        rule.action = .deny
        #expect(FilterConfiguration(rules: [rule], groups: [Fx.group]).fingerprint != config.fingerprint)
    }

    @Test func aReusedBlocklistIndexFollowsNewVersionsOfAList() {
        var list = Fx.blocklist(["ads.example"])
        let first = RuleEngine(FilterConfiguration(groups: [Fx.group], blocklists: [list], mode: .silentAllow), countryOf: nil)
        let rulesOnly = RuleEngine(FilterConfiguration(rules: [Fx.rule(.allow, server: .host("ok.example"))], groups: [Fx.group],
                                                       blocklists: [list], mode: .silentAllow), reusing: first, countryOf: nil)
        #expect(rulesOnly.evaluate(Fx.req(host: "ads.example", ip: nil)).action == .deny)
        list.entries = ["track.example"].compactMap(BlocklistEntry.init)
        list.updatedAt = list.updatedAt.addingTimeInterval(1)
        let reimported = RuleEngine(FilterConfiguration(groups: [Fx.group], blocklists: [list], mode: .silentAllow), reusing: rulesOnly, countryOf: nil)
        #expect(reimported.evaluate(Fx.req(host: "ads.example", ip: nil)).action == .allow)
        #expect(reimported.evaluate(Fx.req(host: "track.example", ip: nil)).action == .deny)
    }
}

@Suite("Blocklist shipping") struct BlocklistShippingTests {
    @Test func entriesTravelOnlyWhenTheExtensionLacksThem() throws {
        var shipping = BlocklistShipping()
        var list = Fx.blocklist(["ads.example", "*.track.example"])
        var config = FilterConfiguration(groups: [Fx.group], blocklists: [list])
        let first = shipping.update(for: config)
        #expect(first.contents.map(\.version) == [list.version] && first.configuration.blocklists[0].entries.isEmpty)

        config.rules = [Fx.rule(.deny, server: .host("x.example"))]
        #expect(shipping.update(for: config).contents.isEmpty)

        list.entries.append(BlocklistEntry("more.example")!)
        list.updatedAt = list.updatedAt.addingTimeInterval(5)
        config.blocklists = [list]
        #expect(shipping.update(for: config).contents.map(\.version.id) == [list.id])

        shipping.reset()
        #expect(shipping.update(for: config).contents.count == 1)
    }

    @Test func theExtensionStoreFillsListsAndAsksForMissingOnes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("egron-lists-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var shipping = BlocklistShipping()
        let list = Fx.blocklist(["ads.example"])
        let config = FilterConfiguration(groups: [Fx.group], blocklists: [list])
        let full = BlocklistContentStore(directory: dir).merge(shipping.update(for: config))
        #expect(full?.blocklists.first?.entries == list.entries)

        // A later update without contents is filled from the files a new extension process reads.
        let restarted = BlocklistContentStore(directory: dir)
        let filled = restarted.merge(shipping.update(for: config))
        #expect(filled?.blocklists.first?.entries == list.entries)
        var slim = config
        slim.blocklists[0].entries = []
        #expect(restarted.fill(slim).blocklists.first?.entries == list.entries)

        // A store without the list asks for it.
        #expect(BlocklistContentStore(directory: nil).merge(shipping.update(for: config)) == nil)

        // A removed list's file goes with it.
        _ = restarted.merge(shipping.update(for: FilterConfiguration(groups: [Fx.group])))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(list.id.uuidString).json").path))
    }

    @Test func anUninstallStopsWritingListsUntilTheAppSendsThemAgain() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("egron-lists-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = Fx.blocklist(["ads.example"])
        let config = FilterConfiguration(groups: [Fx.group], blocklists: [list])
        let listFile = dir.appendingPathComponent("\(list.id.uuidString).json")

        // The folder is made on the first write, not when the store opens.
        let store = BlocklistContentStore(directory: dir)
        #expect(!FileManager.default.fileExists(atPath: dir.path))
        var shipping = BlocklistShipping()
        _ = store.merge(shipping.update(for: config))
        #expect(FileManager.default.fileExists(atPath: listFile.path))

        // The extension deletes its folder after `forgetAll()`; nothing writes it back until the app sends a list.
        store.forgetAll()
        try? FileManager.default.removeItem(at: dir)
        #expect(store.fill(config).blocklists.first?.entries == list.entries)
        #expect(!FileManager.default.fileExists(atPath: dir.path))
        #expect(store.merge(shipping.update(for: config))?.blocklists.first?.entries == list.entries)
        #expect(FileManager.default.fileExists(atPath: listFile.path))

        // A list forgotten and not sent again is asked for.
        store.forgetAll()
        #expect(store.merge(shipping.update(for: config)) == nil)
        shipping.reset()
        #expect(store.merge(shipping.update(for: config))?.blocklists.first?.entries == list.entries)
    }

    @Test func aConfigurationSavedWithEntriesIsKept() {
        let list = Fx.blocklist(["ads.example"])
        let store = BlocklistContentStore(directory: nil)
        let filled = store.fill(FilterConfiguration(groups: [Fx.group], blocklists: [list]))
        #expect(filled.blocklists.first?.entries == list.entries)
        var shipping = BlocklistShipping()
        _ = shipping.update(for: FilterConfiguration(groups: [Fx.group], blocklists: [list]))
        #expect(store.merge(shipping.update(for: FilterConfiguration(groups: [Fx.group], blocklists: [list])))?.blocklists.first?.entries == list.entries)
    }
}

@Suite("Recent UDP peers at capacity") struct RecentUDPPeersCapacityTests {
    @Test func aRefreshedPeerOutlivesOlderOnesAndTheTableStaysBounded() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var peers = RecentUDPPeers(lifetime: 3600, capacity: 3)
        peers.recordSent(pid: 1, ip: "10.0.0.1", port: 443, at: t0)
        peers.recordSent(pid: 1, ip: "10.0.0.2", port: 443, at: t0.addingTimeInterval(1))
        peers.recordSent(pid: 1, ip: "10.0.0.1", port: 443, at: t0.addingTimeInterval(2))
        peers.recordSent(pid: 1, ip: "10.0.0.3", port: 443, at: t0.addingTimeInterval(3))
        peers.recordSent(pid: 1, ip: "10.0.0.4", port: 443, at: t0.addingTimeInterval(4))
        let now = t0.addingTimeInterval(5)
        #expect(!peers.isReply(pid: 1, from: "10.0.0.2", port: 443, at: now))
        #expect(peers.isReply(pid: 1, from: "10.0.0.1", port: 443, at: now) && peers.isReply(pid: 1, from: "10.0.0.4", port: 443, at: now))

        var many = RecentUDPPeers(lifetime: 300, capacity: 8192)
        for i in 0..<100_000 {
            many.recordSent(pid: Int32(i % 7), ip: "10.\(i >> 16 & 255).\(i >> 8 & 255).\(i & 255)", port: 443, at: t0.addingTimeInterval(Double(i) / 1000))
        }
        #expect(many.count == 8192)
    }
}

@Suite("Process exit watcher") struct ProcessExitWatcherTests {
    @Test func reportsTheAppOnceItsLastProcessExits() async throws {
        let started = ContinuousClock.now
        let first = Process(), second = Process()
        for (p, delay) in [(first, "0.1"), (second, "0.4")] {
            p.executableURL = URL(fileURLWithPath: "/bin/sleep")
            p.arguments = [delay]
            try p.run()
        }
        let exited = AsyncStream<String>.makeStream()
        let watcher = ProcessExitWatcher { exited.continuation.yield($0) }
        watcher.watch(pid: first.processIdentifier, key: "/bin/sleep")
        watcher.watch(pid: second.processIdentifier, key: "/bin/sleep")
        var iterator = exited.stream.makeAsyncIterator()
        let key = await iterator.next()
        #expect(key == "/bin/sleep")
        // Reported after the second process (0.4 s), not the first (0.1 s). `Process.isRunning` is not checked: Foundation
        // reaps the process on its own queue, which can still be running when the kernel's exit event arrives.
        #expect(ContinuousClock.now - started >= .milliseconds(300))
        #expect(watcher.watchedCount == 0)
    }

    @Test func aProcessThatAlreadyExitedCountsAtOnce() async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try p.run()
        p.waitUntilExit()
        let exited = AsyncStream<String>.makeStream()
        let watcher = ProcessExitWatcher { exited.continuation.yield($0) }
        watcher.watch(pid: p.processIdentifier, key: "gone")
        var iterator = exited.stream.makeAsyncIterator()
        #expect(await iterator.next() == "gone")
    }
}

@Suite("Running code identity") struct RunningCodeIdentityTests {
    @Test func theAuditTokenPathNamesThisProcessByItsExecutable() throws {
        var token = audit_token_t()
        var count = mach_msg_type_number_t(MemoryLayout<audit_token_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &token) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count) }
        }
        try #require(status == KERN_SUCCESS)
        let resolver = AppIdentityResolver()
        let running = resolver.identity(auditToken: token, fallbackName: "self")
        let onDisk = resolver.identity(executablePath: try #require(AppIdentityResolver.executablePath(pid: getpid())))
        // Only the path is compared: what runs can differ from the file (the test helper runs as ad hoc code while its
        // file carries Apple's distribution signature), and the running code is what counts.
        #expect(running.path == onDisk.path && running.name == onDisk.name)
        #expect(resolver.identity(auditToken: token, fallbackName: "self") == running)
    }

    @Test func anAppleToolIsCheckedAsRunningAppleCode() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["2"]
        try p.run()
        defer { p.terminate() }
        let app = try #require(AppIdentityResolver().runningIdentity(pid: p.processIdentifier))
        #expect(app.path == "/bin/sleep" && app.signing.kind == .appleSystem)
    }

    @Test func aBundledAppIsNamedByItsExecutableNotItsBundle() throws {
        let pgrep = Process(), pipe = Pipe()
        pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        pgrep.arguments = ["-x", "Finder"]
        pgrep.standardOutput = pipe
        try pgrep.run()
        pgrep.waitUntilExit()
        let found = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").first
        guard let found, let pid = Int32(found) else { return }   // no Finder (headless session)
        let app = try #require(AppIdentityResolver().runningIdentity(pid: pid))
        #expect(app.path.hasSuffix("Finder.app/Contents/MacOS/Finder") && app.bundleID == "com.apple.finder")
        #expect(app.helperName == nil && app.signing.kind == .appleSystem)
    }
}
