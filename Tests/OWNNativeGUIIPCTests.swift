import Darwin
import Foundation
#if canImport(PortsKiller)
@testable import PortsKiller
#endif

@MainActor
enum OWNNativeGUIIPCChecks {
    enum Failure: Error { case expectation(Int) }
    private static func check(_ value: Bool, line: Int = #line) throws {
        guard value else { throw Failure.expectation(line) }
    }

    private final class Gate: OWNNativeGUISessionGate {
        var unavailable = false
        var stamp: UInt32 = 0
        func check() throws { if unavailable { throw OWNNativeGUIBrokerFailure.sessionUnavailable } }
        func physicalActivityStamp() -> [UInt32] { [stamp] }
    }

    private final class Fixture: OWNNativeGUIIPCFixtureExecutor {
        var currentDisposableFixtureLease: OWNNativeGUILease? =
            .init(id: UUID(), capabilities: .all, expiresAt: ContinuousClock.now + .seconds(60))
        var calls = 0
        var interruptions = 0
        var delay: Duration = .zero
        var fail = false
        func executeDisposableFixture(plan: Data, leaseID: UUID) async throws -> OWNAutomationReport {
            guard currentDisposableFixtureLease?.id == leaseID else { throw Failure.expectation(#line) }
            calls += 1
            if delay > .zero { try await Task.sleep(for: delay) }
            if fail { throw OWNNativeGUIBrokerFailure.operationFailed }
            return .init(completedSteps: 1, observationCount: 2, performedActions: 1,
                         finalRevision: 2, elapsedMilliseconds: 15)
        }
        func interruptDisposableFixture(leaseID: UUID) {
            if currentDisposableFixtureLease?.id == leaseID { interruptions += 1; currentDisposableFixtureLease = nil }
        }
    }

    private static let plan = Data(#"{"version":1,"timeout_ms":1000,"steps":[{"op":"press","selector":{"role":"AXButton","label":"Commit"}}]}"#.utf8)
    private static let otherPlan = Data(#"{"version":1,"timeout_ms":1000,"steps":[{"op":"press","selector":{"role":"AXButton","label":"Reset"}}]}"#.utf8)
    private static let unsafePlan = Data(#"{"version":1,"timeout_ms":1000,"steps":[{"op":"setText","selector":{"role":"AXTextField","label":"Input"},"text":"unapproved"}]}"#.utf8)

    static func run() async throws {
        guard let identity = ProcessIdentityReader.read(pid: getpid()) else { throw Failure.expectation(#line) }
        let peer = OWNNativeGUIIPCPeer(pid: getpid(), uid: getuid(), identity: identity)
        let actor = OWNNativeGUIIPCActor(deviceID: UUID(), sessionID: "fixture-session", actorAlias: String(repeating: "a", count: 24), peer: peer)
        let gate = Gate(), fixture = Fixture()
        let authorizer = OWNNativeGUIIPCAuthorizer(fixture: fixture, gate: gate)
        let lease = fixture.currentDisposableFixtureLease!.id
        func issue(ttl: Duration = .seconds(2)) throws -> OWNNativeGUIIPCRequest {
            try authorizer.issueOwnerBinding(actor: actor, selectedLeaseID: fixture.currentDisposableFixtureLease!.id,
                exactPlan: plan, ttl: ttl)
        }
        func framed(_ request: OWNNativeGUIIPCRequest) throws -> Data {
            try OWNNativeGUIIPCCodec.frame(OWNNativeGUIIPCCodec.encode(request))
        }
        func handle(_ request: OWNNativeGUIIPCRequest) async throws -> OWNNativeGUIIPCResponse {
            await authorizer.handle(frame: try framed(request), authenticatedActor: actor)
        }

        do { _ = try authorizer.issueOwnerBinding(actor: actor, selectedLeaseID: lease, exactPlan: unsafePlan); throw Failure.expectation(#line) }
        catch OWNNativeGUIIPCFailure.invalidScope {}
        do { _ = try authorizer.issueOwnerBinding(actor: actor, selectedLeaseID: UUID(), exactPlan: plan); throw Failure.expectation(#line) }
        catch OWNNativeGUIIPCFailure.invalidScope {}
        try check(!OWNNativeGUIIPCAuthorizer.isFixturePlan(plan, capabilities: .observe))

        let request = try issue()
        let bytes = try OWNNativeGUIIPCCodec.encode(request)
        try check(try OWNNativeGUIIPCCodec.decode(bytes) == request)
        let frame = try framed(request)
        try check(try OWNNativeGUIIPCCodec.unframe(frame) == bytes)
        do { _ = try OWNNativeGUIIPCCodec.unframe(frame + Data([0])); throw Failure.expectation(#line) }
        catch OWNNativeGUIIPCFailure.malformed {}
        do {
            let duplicate = Data(("{\"version\":1," + String(decoding: bytes, as: UTF8.self).dropFirst()).utf8)
            _ = try OWNNativeGUIIPCCodec.decode(duplicate); throw Failure.expectation(#line)
        } catch OWNNativeGUIIPCFailure.malformed {}
        do {
            let target = Data(("{\"pid\":\"1\"," + String(decoding: bytes, as: UTF8.self).dropFirst()).utf8)
            _ = try OWNNativeGUIIPCCodec.decode(target); throw Failure.expectation(#line)
        } catch OWNNativeGUIIPCFailure.malformed {}
        do { _ = try OWNNativeGUIIPCCodec.decode(Data(repeating: 0, count: OWNNativeGUIIPCCodec.maximumRequestBytes + 1)); throw Failure.expectation(#line) }
        catch OWNNativeGUIIPCFailure.malformed {}

        let mismatches: [OWNNativeGUIIPCRequest] = [
            .init(deviceID: UUID(), sessionID: request.sessionID, leaseID: request.leaseID, actorAlias: request.actorAlias, nonce: request.nonce, plan: request.plan),
            .init(deviceID: request.deviceID, sessionID: "other-session", leaseID: request.leaseID, actorAlias: request.actorAlias, nonce: request.nonce, plan: request.plan),
            .init(deviceID: request.deviceID, sessionID: request.sessionID, leaseID: UUID(), actorAlias: request.actorAlias, nonce: request.nonce, plan: request.plan),
            .init(deviceID: request.deviceID, sessionID: request.sessionID, leaseID: request.leaseID, actorAlias: String(repeating: "b", count: 24), nonce: request.nonce, plan: request.plan),
            .init(deviceID: request.deviceID, sessionID: request.sessionID, leaseID: request.leaseID, actorAlias: request.actorAlias, nonce: String(repeating: "0", count: 64), plan: request.plan),
            .init(deviceID: request.deviceID, sessionID: request.sessionID, leaseID: request.leaseID, actorAlias: request.actorAlias, nonce: request.nonce, plan: otherPlan)
        ]
        for mismatch in mismatches {
            let denied = try await handle(mismatch)
            try check(denied.status == .denied && fixture.calls == 0)
        }
        let wrongActor = OWNNativeGUIIPCActor(deviceID: actor.deviceID, sessionID: actor.sessionID, actorAlias: actor.actorAlias,
            peer: .init(pid: peer.pid, uid: peer.uid, identity: .init(ownerUID: peer.uid, startTimeSeconds: identity.startTimeSeconds + 1, startTimeMicroseconds: identity.startTimeMicroseconds)))
        let spoofed = await authorizer.handle(frame: frame, authenticatedActor: wrongActor)
        try check(spoofed.status == .denied && fixture.calls == 0)
        let result = try await handle(request)
        try check(result.status == .completed && result.report?.actions == 1 && fixture.calls == 1)
        let response = try OWNNativeGUIIPCCodec.unframe(result.framed(), maximum: OWNNativeGUIIPCCodec.maximumResponseBytes)
        try check(try JSONDecoder().decode(OWNNativeGUIIPCResponse.self, from: response) == result)
        let responseText = String(decoding: response, as: UTF8.self)
        try check(!responseText.contains(request.nonce) && !responseText.contains("Commit"))
        let replay = try await handle(request)
        try check(replay.status == .denied && fixture.calls == 1)

        let expired = try issue(ttl: .milliseconds(20))
        try await Task.sleep(for: .milliseconds(30))
        let expiredResult = try await handle(expired)
        try check(expiredResult.status == .denied)
        let locked = try issue()
        gate.unavailable = true
        let lockedResult = try await handle(locked)
        gate.unavailable = false
        let lockedReplay = try await handle(locked)
        try check(lockedResult.status == .denied && lockedReplay.status == .denied)
        let moved = try issue()
        gate.stamp += 1
        let movedResult = try await handle(moved)
        try check(movedResult.status == .denied)
        let revoked = try issue()
        authorizer.revoke()
        let revokedResult = try await handle(revoked)
        try check(revokedResult.status == .denied)

        let uncertain = try issue()
        fixture.fail = true
        let uncertainResult = try await handle(uncertain)
        fixture.fail = false
        let uncertainReplay = try await handle(uncertain)
        try check(uncertainResult.status == .uncertain && uncertainReplay.status == .denied && fixture.calls == 2)

        let slow = try issue()
        fixture.delay = .milliseconds(250)
        let active = Task { @MainActor in try await handle(slow) }
        try await Task.sleep(for: .milliseconds(40))
        let concurrent = try await handle(slow)
        try check(concurrent.status == .busy)
        gate.stamp += 1
        let interrupted = try await active.value
        try check(interrupted.status == .interrupted && fixture.interruptions == 1 && fixture.calls == 3)
        let afterInterrupt = try await handle(slow)
        try check(afterInterrupt.status == .denied)
    }

    /// Disposable Unix endpoint, no GUI or Internet. Can use a distinct
    /// standalone helper process to prove getpeereid + LOCAL_PEERPID.
    static func verifyKernelPeer(executable: URL? = nil) async throws {
        let directory = URL(fileURLWithPath: "/private/tmp/own-ipc-" + UUID().uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("fixture.sock")
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        try check(listener >= 0)
        defer { close(listener) }
        var address = try socketAddress(path.path)
        let addressLength = socklen_t(address.sun_len)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, addressLength) }
        }
        try check(bound == 0 && chmod(path.path, 0o600) == 0 && listen(listener, 1) == 0)
        var child: Process?
        var client: Int32 = -1
        if let executable {
            let process = Process()
            process.executableURL = executable
            process.arguments = ["--own-ipc-test-peer", path.path]
            try process.run()
            child = process
        } else {
            client = try connectPeer(path.path)
        }
        defer {
            if client >= 0 { close(client) }
            if let child, child.isRunning { child.terminate() }
        }
        var poller = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        try check(poll(&poller, 1, 2000) > 0)
        let accepted = accept(listener, nil, nil)
        try check(accepted >= 0)
        defer { close(accepted) }
        guard let peer = OWNNativeGUIIPCPeer.inspectAcceptedSocket(accepted, privateSocket: path) else { throw Failure.expectation(#line) }
        try check(peer.pid == (child?.processIdentifier ?? getpid()) && peer.uid == getuid() && peer.isCurrentOwnerProcess)
        try check(chmod(path.path, 0o644) == 0)
        try check(OWNNativeGUIIPCPeer.inspectAcceptedSocket(accepted, privateSocket: path) == nil)
        try check(chmod(path.path, 0o600) == 0)
        try check(OWNNativeGUIIPCPeer.inspectAcceptedSocket(accepted, privateSocket: directory.appendingPathComponent("other.sock")) == nil)
        if let child {
            var noSignal: Int32 = 1
            _ = setsockopt(accepted, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
            var byte: UInt8 = 1
            _ = send(accepted, &byte, 1, 0)
            for _ in 0..<30 where child.isRunning { try await Task.sleep(for: .milliseconds(20)) }
            try check(!child.isRunning && child.terminationStatus == 0)
            try check(!peer.isCurrentOwnerProcess)
        }
    }

    private static func socketAddress(_ path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        let bytes = Array(path.utf8) + [UInt8(0)]
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count <= capacity else { throw Failure.expectation(#line) }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size - capacity + bytes.count)
        withUnsafeMutableBytes(of: &address.sun_path) { destination in destination.copyBytes(from: bytes) }
        return address
    }
    private static func connectPeer(_ path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.expectation(#line) }
        var address = try socketAddress(path)
        let length = socklen_t(address.sun_len)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, length) }
        }
        guard result == 0 else { close(fd); throw Failure.expectation(#line) }
        return fd
    }
    static func runPeerChild(path: String) throws {
        let fd = try connectPeer(path)
        defer { close(fd) }
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&descriptor, 1, 3000) > 0 else { throw Failure.expectation(#line) }
        var byte: UInt8 = 0
        guard read(fd, &byte, 1) == 1, byte == 1 else { throw Failure.expectation(#line) }
    }
}

#if canImport(XCTest)
import XCTest
final class OWNNativeGUIIPCTests: XCTestCase {
    @MainActor func testContracts() async throws {
        try await OWNNativeGUIIPCChecks.run()
        try await OWNNativeGUIIPCChecks.verifyKernelPeer()
    }
}
#endif
