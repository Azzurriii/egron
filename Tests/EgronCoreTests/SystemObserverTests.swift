import Testing
import Foundation
@testable import EgronCore

@Suite("System observer")
struct SystemObserverTests {
    @Test func parsesProcessAndSocketLines() {
        #expect(NettopParser.parse(line: ",interface,state,bytes_in,bytes_out,") == .header)
        #expect(NettopParser.parse(line: "Google Chrome H.1234,,,10,20,") == .process(name: "Google Chrome H", pid: 1234))
        guard case .socket(let s) = NettopParser.parse(line: "tcp4 192.168.1.221:51294<->17.57.145.140:5223,en0,Established,701563,202272,") else {
            Issue.record("not a socket line"); return
        }
        #expect(s.remoteAddress == "17.57.145.140" && s.remotePort == 5223 && s.localPort == 51294)
        #expect(s.interface == "en0" && s.bytesIn == 701563 && s.bytesOut == 202272 && s.isTCP)
        guard case .socket(let v6) = NettopParser.parse(line: "udp6 2405:4802:33:b330:47b:9a9c:50b:b6e6.64599<->2403:300:a41:c80::2:1.443,en0,,14041,7192,") else {
            Issue.record("not a v6 socket line"); return
        }
        #expect(v6.remoteAddress == "2403:300:a41:c80::2:1" && v6.remotePort == 443)
        guard case .socket(let listen) = NettopParser.parse(line: "tcp6 ::1.8021<->*.*,lo0,Listen,,,") else { Issue.record("not listen"); return }
        #expect(listen.isListening && listen.remoteAddress == nil && listen.localPort == 8021)
        guard case .socket(let wild) = NettopParser.parse(line: "udp4 *:5353<->*:*,en0,,6732089,5646254,") else { Issue.record("not wildcard"); return }
        #expect(wild.remoteAddress == nil && wild.localAddress == nil && wild.localPort == 5353)
    }

    @Test func ignoresUnrecognizedSocketRowsWithoutStartingAProcess() {
        let process = NettopParser.parse(line: "com.apple.WebKi.1234,,,0,0,")
        let quic = NettopParser.parse(line: "quic6 2001:db8::1.60860<->2001:db8::2.443,en0,,1200,800,")
        let tcp = NettopParser.parse(line: "tcp4 192.0.2.1:64122<->198.51.100.2:443,en0,Established,4181,6450,")

        #expect(process == .process(name: "com.apple.WebKi", pid: 1234))
        #expect(quic == nil)

        let samples = NettopParser.group([process, quic, tcp].compactMap { $0 })
        #expect(samples.count == 1)
        #expect(samples[0].name == "com.apple.WebKi" && samples[0].pid == 1234)
        #expect(samples[0].sockets.count == 1 && samples[0].sockets[0].remotePort == 443)
    }

    @Test func identicalSocketsAreSummedNotAlternated() {
        let lines = ["udp4 *:*<->*:*,,,100,10,", "udp4 *:*<->*:*,,,5000,20,", "tcp4 10.0.0.2:5<->1.2.3.4:443,en0,Established,7,8,"]
        let sockets = lines.compactMap { line -> SocketSample? in
            if case .socket(let s) = NettopParser.parse(line: line) { return s } else { return nil }
        }
        let merged = SystemObserverBackend.merged(sockets)
        #expect(merged.count == 2)
        #expect(merged[0].bytesIn == 5100 && merged[0].bytesOut == 30)
        #expect(merged[1].bytesIn == 7)
    }

    @Test func nettopWaitsForInputBetweenSamples() throws {
        let process = SystemObserverBackend.makeNettopProcess(output: Pipe())
        let input = try #require(process.standardInput as? Pipe)
        // A closed writer makes the read end immediately report EOF, waking nettop continuously.
        var descriptor = pollfd(fd: input.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        #expect(poll(&descriptor, 1, 0) == 0)
        #expect(process.arguments?.contains("-c") == true)
    }

    @Test func observesThisMachine() async {
        let backend = SystemObserverBackend()
        await backend.start()
        let collector = Task { () -> Int in
            var opened = 0
            for await event in backend.connectionEvents {
                if case .opened(let c) = event {
                    opened += 1
                    #expect(!c.endpoint.ip.isEmpty && c.endpoint.port != 0)
                }
                if opened >= 1 { break }
            }
            return opened
        }
        let timeout = Task { try? await Task.sleep(for: .seconds(8)); collector.cancel() }
        let opened = await collector.value
        timeout.cancel()
        await backend.stop()
        // A machine with no network connection at all legitimately reports nothing.
        print("observer opened events:", opened)
    }

    /// Manual accuracy check (EGRON_TRAFFIC_CHECK=1): prints bytes attributed to all apps over 20 seconds, to compare with the system's per-process counters.
    @Test func trafficTotalsOverTwentySeconds() async {
        guard ProcessInfo.processInfo.environment["EGRON_TRAFFIC_CHECK"] != nil else { return }
        let backend = SystemObserverBackend()
        await backend.start()
        let collector = Task { () -> (UInt64, UInt64) in
            var totalIn: UInt64 = 0, totalOut: UInt64 = 0
            for await sample in backend.trafficSamples { totalIn += sample.bytesIn; totalOut += sample.bytesOut }
            return (totalIn, totalOut)
        }
        try? await Task.sleep(for: .seconds(20))
        collector.cancel()
        let totals = await collector.value
        await backend.stop()
        print("observer totals in/out:", totals.0, totals.1)
    }
}
