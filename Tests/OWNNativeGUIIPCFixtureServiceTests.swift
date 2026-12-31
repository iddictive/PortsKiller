import AppKit
import ApplicationServices
import Darwin
import Foundation
#if canImport(PortsKiller)
@testable import PortsKiller
#endif

@MainActor
enum OWNNativeGUIIPCFixtureServiceChecks {
    enum Failure: Error { case expectation(Int); case fixtureUnavailable }
    private static func check(_ value: Bool, line: Int = #line) throws {
        guard value else { throw Failure.expectation(line) }
    }

    private final class Gate: OWNNativeGUISessionGate {
        var locked = false
        var physical: UInt32 = 0
        func check() throws { if locked { throw OWNNativeGUIBrokerFailure.sessionUnavailable } }
        func physicalActivityStamp() -> [UInt32] { [physical] }
    }

    private final class Mock: OWNNativeGUIIPCFixtureExecutor {
        var currentDisposableFixtureLease: OWNNativeGUILease? =
            .init(id: UUID(), capabilities: .all, expiresAt: ContinuousClock.now + .seconds(30))
        var actions = 0
        var interrupted = false
        func executeDisposableFixture(plan: Data, leaseID: UUID) async throws -> OWNAutomationReport {
            guard currentDisposableFixtureLease?.id == leaseID else { throw Failure.expectation(#line) }
            actions += 1
            return .init(completedSteps: 1, observationCount: 2, performedActions: 1,
                         finalRevision: 2, elapsedMilliseconds: 10)
        }
        func interruptDisposableFixture(leaseID: UUID) {
            if currentDisposableFixtureLease?.id == leaseID { interrupted = true; currentDisposableFixtureLease = nil }
        }
    }

    private final class Helper {
        let process = Process()
        let input = Pipe(), output = Pipe(), timing = Pipe()
        init(executable: URL, socket: URL) throws {
            process.executableURL = executable
            process.arguments = ["--own-ipc-service-peer", socket.path]
            process.standardInput = input
            process.standardOutput = output
            process.standardError = timing
            try process.run()
            // Close our unused pipe ends. The helper gets its private frame
            // only from stdin; nonce and plan never enter argv or logs.
            input.fileHandleForReading.closeFile()
            output.fileHandleForWriting.closeFile()
            timing.fileHandleForWriting.closeFile()
        }
        func actor() throws -> OWNNativeGUIIPCActor {
            guard let identity = ProcessIdentityReader.read(pid: process.processIdentifier),
                  identity.ownerUID == getuid() else { throw Failure.expectation(#line) }
            return .init(deviceID: UUID(), sessionID: "owned-fixture-helper",
                         actorAlias: String(repeating: "a", count: 24),
                         peer: .init(pid: process.processIdentifier, uid: getuid(), identity: identity))
        }
        func send(_ frame: Data) throws {
            try input.fileHandleForWriting.write(contentsOf: frame)
            try input.fileHandleForWriting.close()
        }
        func result() async throws -> (OWNNativeGUIIPCResponse, Double) {
            let deadline = ContinuousClock.now + .seconds(6)
            while process.isRunning, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            guard !process.isRunning, process.terminationStatus == 0 else { throw Failure.expectation(#line) }
            let bytes = try output.fileHandleForReading.read(upToCount: OWNNativeGUIIPCCodec.maximumResponseBytes + 5) ?? Data()
            let raw = try OWNNativeGUIIPCCodec.unframe(bytes, maximum: OWNNativeGUIIPCCodec.maximumResponseBytes)
            let response = try JSONDecoder().decode(OWNNativeGUIIPCResponse.self, from: raw)
            let metric = try timing.fileHandleForReading.read(upToCount: 1024) ?? Data()
            guard let line = String(decoding: metric, as: UTF8.self).split(whereSeparator: \.isNewline).last,
                  let micros = Int(line), micros >= 0 else { throw Failure.expectation(#line) }
            return (response, Double(micros) / 1000)
        }
        func stop() { if process.isRunning { process.terminate() } }
    }

    static let pressPlan = Data(#"{"version":1,"timeout_ms":1000,"steps":[{"op":"press","selector":{"role":"AXButton","label":"Commit"}}]}"#.utf8)
    static let proofPlan = Data(#"{"version":1,"timeout_ms":3000,"steps":[{"op":"setText","selector":{"role":"AXTextField","label":"Input"},"text":"fixture text"},{"op":"press","selector":{"role":"AXButton","label":"Commit"}},{"op":"assertValue","selector":{"role":"AXStaticText","label":"Output"},"value":"Committed: fixture text"}]}"#.utf8)

    static func runSocketContracts(executable: URL) async throws {
        let mock = Mock(), gate = Gate()
        let service = try OWNNativeGUIIPCFixtureService(fixtureForTest: mock, gate: gate)
        defer { service.cancel() }
        let helper = try Helper(executable: executable, socket: service.socketURL)
        defer { helper.stop() }
        let frame = try service.issueOwnerRequest(actor: helper.actor(), exactPlan: pressPlan)
        try helper.send(frame)
        let result = try await service.serveOne()
        let callback = try await helper.result()
        try check(result == callback.0 && result.status == .completed && mock.actions == 1 && mock.interrupted)
        try check(!PortsKillerStorage.pathExists(service.socketURL))
        do { _ = try await service.serveOne(); throw Failure.expectation(#line) }
        catch OWNNativeGUIIPCFixtureService.Failure.alreadyServed {}

        // The exact frame copied to another process is still denied by the
        // kernel peer binding before it can execute or get a callback.
        let mismatchFixture = Mock()
        let mismatch = try OWNNativeGUIIPCFixtureService(fixtureForTest: mismatchFixture, gate: gate)
        defer { mismatch.cancel() }
        let approved = try Helper(executable: executable, socket: mismatch.socketURL)
        defer { approved.stop() }
        let outsider = try Helper(executable: executable, socket: mismatch.socketURL)
        defer { outsider.stop() }
        let copiedFrame = try mismatch.issueOwnerRequest(actor: approved.actor(), exactPlan: pressPlan)
        try outsider.send(copiedFrame)
        do { _ = try await mismatch.serveOne(); throw Failure.expectation(#line) }
        catch OWNNativeGUIIPCFixtureService.Failure.denied {}
        try check(mismatchFixture.actions == 0 && !PortsKillerStorage.pathExists(mismatch.socketURL))

        // A valid exact peer cannot append bytes or a second request.
        let malformedFixture = Mock()
        let malformed = try OWNNativeGUIIPCFixtureService(fixtureForTest: malformedFixture, gate: gate)
        defer { malformed.cancel() }
        let extra = try Helper(executable: executable, socket: malformed.socketURL)
        defer { extra.stop() }
        let extraFrame = try malformed.issueOwnerRequest(actor: extra.actor(), exactPlan: pressPlan)
        try extra.send(extraFrame + Data([0]))
        do { _ = try await malformed.serveOne(); throw Failure.expectation(#line) }
        catch OWNNativeGUIIPCFixtureService.Failure.malformed {}
        try check(malformedFixture.actions == 0)

        // Session lock and physical user activity after issuance deny execution.
        for lock in [true, false] {
            let blockedFixture = Mock(), blockedGate = Gate()
            let blocked = try OWNNativeGUIIPCFixtureService(fixtureForTest: blockedFixture, gate: blockedGate)
            defer { blocked.cancel() }
            let peer = try Helper(executable: executable, socket: blocked.socketURL)
            defer { peer.stop() }
            let binding = try blocked.issueOwnerRequest(actor: peer.actor(), exactPlan: pressPlan)
            if lock { blockedGate.locked = true } else { blockedGate.physical += 1 }
            try peer.send(binding)
            let server = try await blocked.serveOne()
            let client = try await peer.result()
            try check(server == client.0 && server.status == .denied && blockedFixture.actions == 0)
        }

        // Owner cancellation while waiting for connection clears socket/grant.
        let abortedFixture = Mock()
        let aborted = try OWNNativeGUIIPCFixtureService(fixtureForTest: abortedFixture, gate: gate)
        defer { aborted.cancel() }
        let idlePeer = try Helper(executable: executable, socket: aborted.socketURL)
        defer { idlePeer.stop() }
        _ = try aborted.issueOwnerRequest(actor: idlePeer.actor(), exactPlan: pressPlan)
        let waiting = Task { @MainActor in try await aborted.serveOne() }
        try await Task.sleep(for: .milliseconds(40))
        aborted.cancel()
        do { _ = try await waiting.value; throw Failure.expectation(#line) }
        catch OWNNativeGUIIPCFixtureService.Failure.cancelled {}
        try check(abortedFixture.actions == 0 && abortedFixture.interrupted && !PortsKillerStorage.pathExists(aborted.socketURL))
    }

    /// Actual native AX fixture via the owner-selected private broker service.
    /// No system permission prompts or real user apps; no synthetic input.
    static func runNativeFixture(executable: URL) async throws -> Double {
        guard AXIsProcessTrusted(), Bundle.main.bundleIdentifier != nil else { throw Failure.fixtureUnavailable }
        let fixture = Process()
        fixture.executableURL = executable
        fixture.arguments = ["--native-automation-fixture"]
        try fixture.run()
        defer { if fixture.isRunning { fixture.terminate() } }
        let deadline = ContinuousClock.now + .seconds(5)
        var service: OWNNativeGUIIPCFixtureService?
        var last: Error?
        while ContinuousClock.now < deadline, fixture.isRunning {
            do {
                service = try await OWNNativeGUIIPCFixtureService.ownerSelectedFixture(pid: fixture.processIdentifier,
                    approvedControlIDs: [OWNAutomationLabFixture.inputID, OWNAutomationLabFixture.commitID, OWNAutomationLabFixture.outputID],
                    capabilities: .all, ttl: .seconds(15))
                break
            } catch {
                last = error
                // Read-only startup readiness only; never retry an issued plan.
                if let failure = error as? OWNNativeGUIBrokerFailure,
                   failure == .permissionUnavailable || failure == .sessionUnavailable || failure == .userIntervened {
                    throw failure
                }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        guard let service else { throw last ?? Failure.fixtureUnavailable }
        defer { service.cancel() }
        let peer = try Helper(executable: executable, socket: service.socketURL)
        defer { peer.stop() }
        let binding = try service.issueOwnerRequest(actor: peer.actor(), exactPlan: proofPlan)
        try peer.send(binding)
        let server = try await service.serveOne()
        let callback = try await peer.result()
        try check(server == callback.0 && server.status == .completed && server.report?.steps == 3 && server.report?.actions == 2)
        try check(!PortsKillerStorage.pathExists(service.socketURL))
        return callback.1
    }

    /// Standalone test helper mode. It connects to the exact supplied local
    /// path, reads private stdin frame, sends once, half-closes, receives one
    /// bounded response and writes only the response and numeric latency.
    static func runPeerChild(socketPath: String) throws {
        let max = OWNNativeGUIIPCCodec.maximumRequestBytes + 4
        var frame = Data()
        while let chunk = try FileHandle.standardInput.read(upToCount: min(4096, max + 1 - frame.count)), !chunk.isEmpty {
            frame.append(chunk)
            guard frame.count <= max else { throw Failure.expectation(#line) }
            if frame.count == max {
                guard (try FileHandle.standardInput.read(upToCount: 1) ?? Data()).isEmpty else { throw Failure.expectation(#line) }
                break
            }
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.expectation(#line) }
        defer { close(fd) }
        var address = sockaddr_un()
        let path = Array(socketPath.utf8) + [UInt8(0)]
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard path.count <= capacity else { throw Failure.expectation(#line) }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size - capacity + path.count)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
        let length = socklen_t(address.sun_len)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, length) }
        }
        guard result == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw Failure.expectation(#line) }
        var noSignal: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        let start = ContinuousClock.now
        let deadline = start + .seconds(5)
        var offset = 0
        while offset < frame.count, ContinuousClock.now < deadline {
            var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            if poll(&p, 1, 25) <= 0 { continue }
            let count = frame.withUnsafeBytes { send(fd, $0.baseAddress!.advanced(by: offset), frame.count - offset, 0) }
            if count < 0, errno == EAGAIN || errno == EINTR { continue }
            guard count > 0 else { throw Failure.expectation(#line) }
            offset += count
        }
        guard offset == frame.count, shutdown(fd, SHUT_WR) == 0 else { throw Failure.expectation(#line) }
        var callback = Data(), buffer = [UInt8](repeating: 0, count: 1024)
        var ended = false
        while ContinuousClock.now < deadline {
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&p, 1, 25) <= 0 { continue }
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count < 0, errno == EAGAIN || errno == EINTR { continue }
            guard count >= 0 else { throw Failure.expectation(#line) }
            if count == 0 { ended = true; break }
            callback.append(contentsOf: buffer.prefix(count))
            guard callback.count <= OWNNativeGUIIPCCodec.maximumResponseBytes + 4 else { throw Failure.expectation(#line) }
        }
        guard ended, (try? OWNNativeGUIIPCCodec.unframe(callback, maximum: OWNNativeGUIIPCCodec.maximumResponseBytes)) != nil
        else { throw Failure.expectation(#line) }
        let elapsed = start.duration(to: ContinuousClock.now).components
        let microseconds = elapsed.seconds * 1_000_000 + elapsed.attoseconds / 1_000_000_000_000
        try FileHandle.standardOutput.write(contentsOf: callback)
        try FileHandle.standardError.write(contentsOf: Data((String(microseconds) + "\n").utf8))
    }
}
