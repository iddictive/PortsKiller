import AppKit
import Darwin
import Foundation

/// Disposable, one-request local socket. No TCP listener, login item,
/// background service registration, arbitrary app target or client grant API.
@MainActor
final class OWNNativeGUIIPCFixtureService {
    enum Failure: Error, Equatable, Sendable {
        case unavailable, invalidFixture, alreadyIssued, alreadyServed, denied, cancelled, timedOut, malformed
    }

    let socketURL: URL
    private let listener: OneShotUnixListener
    private let executor: any OWNNativeGUIIPCFixtureExecutor
    private let authorizer: OWNNativeGUIIPCAuthorizer
    private let ownerLease: UUID
    private var expected: OWNNativeGUIIPCActor?
    private var issued = false
    private var served = false
    private var cancelled = false

    /// Owner-controlled creation for the app's own exact disposable fixture.
    /// No caller can supply a foreign bundle, window name, arbitrary control,
    /// executor or target through the wire. Production app does not call this.
    static func ownerSelectedFixture(pid: pid_t, approvedControlIDs: Set<String>,
                                     capabilities: OWNNativeGUICapabilities,
                                     ttl: Duration = .seconds(15)) async throws -> OWNNativeGUIIPCFixtureService {
        guard let bundle = Bundle.main.bundleIdentifier, let executable = Bundle.main.executableURL?.resolvingSymlinksInPath(),
              pid > 0, pid != getpid(), let identity = ProcessIdentityReader.read(pid: pid),
              identity.ownerUID == getuid(), let app = NSRunningApplication(processIdentifier: pid),
              app.bundleIdentifier == bundle, app.executableURL?.resolvingSymlinksInPath() == executable,
              !app.isTerminated, !approvedControlIDs.isEmpty,
              approvedControlIDs.isSubset(of: Set(fixtureControls.keys)) else { throw Failure.invalidFixture }
        let broker = OWNNativeGUIBroker()
        var approved = fixtureControls.filter { approvedControlIDs.contains($0.key) }
        for key in approved.keys {
            if !capabilities.contains(.press) { approved[key]?.allowPress = false }
            if !capabilities.contains(.setText) {
                approved[key]?.allowSetText = false
                approved[key]?.allowedText = []
            }
        }
        let lease = try await broker.grantOwnerSelectedApp(pid: pid, expectedBundleID: bundle,
            expectedWindowTitle: OWNAutomationLabFixture.title, approvedControls: approved,
            capabilities: capabilities, ttl: ttl, allowBackgroundFixture: true)
        let executor = BrokerOwnedFixture(broker: broker, leaseID: lease.id, pid: pid, identity: identity,
                                          bundle: bundle, executable: executable)
        do { return try OWNNativeGUIIPCFixtureService(executor: executor, gate: OWNNativeGUISystemGate()) }
        catch { broker.revoke(); throw error }
    }

    private static var fixtureControls: [String: OWNNativeAXBackend.Control] {
        [
            OWNAutomationLabFixture.inputID: .init(label: "Input", role: "AXTextField", allowSetText: true,
                safeValues: ["", OWNAutomationLabFixture.text], allowedText: [OWNAutomationLabFixture.text]),
            OWNAutomationLabFixture.commitID: .init(label: "Commit", role: "AXButton", allowPress: true),
            OWNAutomationLabFixture.resetID: .init(label: "Reset", role: "AXButton", allowPress: true),
            OWNAutomationLabFixture.outputID: .init(label: "Output", role: "AXStaticText",
                safeValues: ["", "Committed: ", OWNAutomationLabFixture.committed])
        ]
    }

    /// Internal deterministic test seam. The owner fixture path above is the
    /// only concrete executable adapter. No production call sites use this.
    init(fixtureForTest: any OWNNativeGUIIPCFixtureExecutor, gate: any OWNNativeGUISessionGate) throws {
        guard let lease = fixtureForTest.currentDisposableFixtureLease else { throw Failure.invalidFixture }
        executor = fixtureForTest
        ownerLease = lease.id
        authorizer = OWNNativeGUIIPCAuthorizer(fixture: fixtureForTest, gate: gate)
        listener = try OneShotUnixListener()
        socketURL = listener.url
    }

    private convenience init(executor: any OWNNativeGUIIPCFixtureExecutor, gate: any OWNNativeGUISessionGate) throws {
        try self.init(fixtureForTest: executor, gate: gate)
    }

    /// Explicit owner action. The already independently approved actor is
    /// bound to exactly one known child process and exact plan. Deliver the
    /// returned frame privately (never in argv, stdout logs, env or storage).
    func issueOwnerRequest(actor: OWNNativeGUIIPCActor, exactPlan: Data,
                           ttl: Duration = .seconds(5)) throws -> Data {
        guard !cancelled, !issued, !served else { throw Failure.alreadyIssued }
        issued = true
        do {
            let request = try authorizer.issueOwnerBinding(actor: actor, selectedLeaseID: ownerLease,
                                                          exactPlan: exactPlan, ttl: ttl)
            expected = actor
            return try OWNNativeGUIIPCCodec.frame(OWNNativeGUIIPCCodec.encode(request))
        } catch {
            cancel()
            throw error
        }
    }

    /// Exactly one accepted connection. Authenticated actor is the owner's
    /// stored binding, not anything supplied by the client. The kernel peer
    /// is independently inspected before reading or passing any request.
    func serveOne(timeout: TimeInterval = 5) async throws -> OWNNativeGUIIPCResponse {
        guard !cancelled, !served, let expected else { throw Failure.alreadyServed }
        served = true
        defer { cancel() }
        let accepted = try await listener.receiveOne(expected: expected.peer, timeout: timeout)
        guard !cancelled, accepted.peer == expected.peer, accepted.peer.isCurrentOwnerProcess else { throw Failure.denied }
        let response = await authorizer.handle(frame: accepted.frame, authenticatedActor: expected)
        try await accepted.connection.sendResponse(response.framed(), timeout: 1)
        return response
    }

    /// Owner cancellation revokes the one-use binding and exact fixture lease.
    /// Already-dispatched AX action may finish; never retry uncertain effects.
    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        listener.cancel()
        authorizer.revoke()
        if executor.currentDisposableFixtureLease?.id == ownerLease {
            executor.interruptDisposableFixture(leaseID: ownerLease)
        }
    }

    @MainActor
    private final class BrokerOwnedFixture: OWNNativeGUIIPCFixtureExecutor {
        let broker: OWNNativeGUIBroker
        let leaseID: UUID
        let pid: pid_t
        let identity: ProcessIdentity
        let bundle: String
        let executable: URL

        init(broker: OWNNativeGUIBroker, leaseID: UUID, pid: pid_t, identity: ProcessIdentity,
             bundle: String, executable: URL) {
            self.broker = broker; self.leaseID = leaseID; self.pid = pid; self.identity = identity
            self.bundle = bundle; self.executable = executable
        }

        var currentDisposableFixtureLease: OWNNativeGUILease? {
            guard ProcessIdentityReader.read(pid: pid) == identity,
                  let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
                  app.bundleIdentifier == bundle, app.executableURL?.resolvingSymlinksInPath() == executable,
                  let selected = broker.selectedLease, selected.id == leaseID else { return nil }
            return selected
        }

        func executeDisposableFixture(plan: Data, leaseID: UUID) async throws -> OWNAutomationReport {
            guard leaseID == self.leaseID, currentDisposableFixtureLease != nil else { throw Failure.invalidFixture }
            return try await broker.execute(planJSON: plan, leaseID: leaseID)
        }

        func interruptDisposableFixture(leaseID: UUID) {
            guard leaseID == self.leaseID else { return }
            broker.interrupt() // This is a private broker; it cannot revoke a different owner's shared grant.
        }
    }
}

/// The listener is never retained by an always-on singleton. A secure random
/// private temp directory is created exclusively; one read claim consumes it.
/// Socket operations are nonblocking and polled on a background queue.
private final class OneShotUnixListener: @unchecked Sendable {
    typealias Failure = OWNNativeGUIIPCFixtureService.Failure
    let url: URL
    private let folder: URL
    private let lock = NSLock()
    private var fd: Int32
    private var claimed = false
    private var cancelled = false

    struct Accepted: Sendable {
        let peer: OWNNativeGUIIPCPeer
        let frame: Data
        let connection: Connection
    }

    init() throws {
        let directory = URL(fileURLWithPath: "/private/tmp/own-ax-ipc-" + UUID().uuidString.lowercased(), isDirectory: true)
        guard mkdir(directory.path, 0o700) == 0 else { throw Failure.unavailable }
        let path = directory.appendingPathComponent("one.sock")
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        var ready = false
        defer {
            if !ready {
                if listener >= 0 { close(listener) }
                unlink(path.path); rmdir(directory.path)
            }
        }
        guard listener >= 0, getuid() == geteuid(), PortsKillerStorage.isPrivateDirectory(directory) else { throw Failure.unavailable }
        var address = sockaddr_un()
        let bytes = Array(path.path.utf8) + [UInt8(0)]
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count <= capacity else { throw Failure.unavailable }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size - capacity + bytes.count)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let length = socklen_t(address.sun_len)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, length) }
        }
        // Private directory protects the socket from other users even before chmod.
        guard result == 0, chmod(path.path, 0o600) == 0, listen(listener, 1) == 0,
              fcntl(listener, F_SETFL, O_NONBLOCK) == 0 else { throw Failure.unavailable }
        folder = directory; url = path; fd = listener
        ready = true
    }

    deinit { closeEndpoint() }

    private var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        let closeNow = lock.withLock {
            cancelled = true
            return !claimed
        }
        if closeNow { closeEndpoint() }
    }

    private func closeEndpoint() {
        let previous = lock.withLock { let old = fd; fd = -1; return old }
        if previous >= 0 {
            close(previous)
            unlink(url.path)
            rmdir(folder.path)
        }
    }

    func receiveOne(expected: OWNNativeGUIIPCPeer, timeout: TimeInterval) async throws -> Accepted {
        guard timeout.isFinite, timeout > 0, timeout <= 5 else { throw Failure.timedOut }
        let descriptor = lock.withLock { () -> Int32 in
            guard !claimed, !cancelled, fd >= 0 else { return -1 }
            claimed = true
            return fd
        }
        guard descriptor >= 0 else { throw Failure.alreadyServed }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async { [self] in
                    do { continuation.resume(returning: try receiveBlocking(descriptor, expected: expected, timeout: timeout)) }
                    catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { cancel() }
    }

    private func receiveBlocking(_ descriptor: Int32, expected: OWNNativeGUIIPCPeer,
                                  timeout: TimeInterval) throws -> Accepted {
        defer { closeEndpoint() }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        try pollReady(descriptor, events: Int16(POLLIN), deadline: deadline, cancelled: { self.isCancelled })
        let client = accept(descriptor, nil, nil)
        guard client >= 0 else { throw Failure.unavailable }
        var keep = false
        defer { if !keep { close(client) } }
        guard let peer = OWNNativeGUIIPCPeer.inspectAcceptedSocket(client, privateSocket: url),
              peer == expected, peer.isCurrentOwnerProcess else { throw Failure.denied }
        // After authenticating, immediately stop accepting any other client.
        closeEndpoint()
        guard fcntl(client, F_SETFL, O_NONBLOCK) == 0 else { throw Failure.unavailable }
        var noSignal: Int32 = 1
        guard setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size)) == 0
        else { throw Failure.unavailable }
        let header = try readExactly(client, count: 4, deadline: deadline)
        let count = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard count > 0, count <= UInt32(OWNNativeGUIIPCCodec.maximumRequestBytes) else { throw Failure.malformed }
        let body = try readExactly(client, count: Int(count), deadline: deadline)
        // Half-close is part of v1: exactly one frame followed by EOF. Any
        // trailing byte, pipelined frame, missing FIN or timeout denies it.
        try pollReady(client, events: Int16(POLLIN), deadline: deadline, cancelled: { self.isCancelled })
        var trailing: UInt8 = 0
        guard read(client, &trailing, 1) == 0, !isCancelled, peer.isCurrentOwnerProcess else { throw Failure.malformed }
        let frame = header + body
        keep = true
        return .init(peer: peer, frame: frame, connection: Connection(fd: client))
    }

    private func readExactly(_ descriptor: Int32, count: Int, deadline: TimeInterval) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < count {
            try pollReady(descriptor, events: Int16(POLLIN), deadline: deadline, cancelled: { self.isCancelled })
            let got = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, min($0.count, count - data.count)) }
            if got < 0, errno == EINTR || errno == EAGAIN { continue }
            guard got > 0 else { throw Failure.malformed }
            data.append(contentsOf: buffer.prefix(got))
        }
        return data
    }

    final class Connection: @unchecked Sendable {
        private let fd: Int32
        private let lock = NSLock()
        private var cancelled = false
        init(fd: Int32) { self.fd = fd }
        deinit { close(fd) }
        private var isCancelled: Bool { lock.withLock { cancelled } }
        func sendResponse(_ frame: Data, timeout: TimeInterval) async throws {
            guard frame.count >= 5, frame.count <= OWNNativeGUIIPCCodec.maximumResponseBytes + 4,
                  timeout.isFinite, timeout > 0, timeout <= 1 else { throw Failure.malformed }
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    DispatchQueue.global(qos: .userInitiated).async { [self] in
                        do {
                            let deadline = ProcessInfo.processInfo.systemUptime + timeout
                            var offset = 0
                            while offset < frame.count {
                                try pollReady(fd, events: Int16(POLLOUT), deadline: deadline, cancelled: { self.isCancelled })
                                let count = frame.withUnsafeBytes { send(fd, $0.baseAddress!.advanced(by: offset), frame.count - offset, 0) }
                                if count < 0, errno == EINTR || errno == EAGAIN { continue }
                                guard count > 0 else { throw Failure.unavailable }
                                offset += count
                            }
                            _ = shutdown(fd, SHUT_WR)
                            continuation.resume()
                        } catch { continuation.resume(throwing: error) }
                    }
                }
            } onCancel: { lock.withLock { cancelled = true } }
        }
    }
}

private func pollReady(_ fd: Int32, events: Int16, deadline: TimeInterval,
                       cancelled: () -> Bool) throws {
    typealias Failure = OWNNativeGUIIPCFixtureService.Failure
    while ProcessInfo.processInfo.systemUptime < deadline {
        guard !cancelled() else { throw Failure.cancelled }
        var descriptor = pollfd(fd: fd, events: events, revents: 0)
        let status = poll(&descriptor, 1, 25)
        if status < 0, errno == EINTR { continue }
        guard status >= 0 else { throw Failure.unavailable }
        if status > 0 {
            guard descriptor.revents & Int16(POLLNVAL | POLLERR) == 0 else { throw Failure.unavailable }
            if descriptor.revents & (events | Int16(POLLHUP)) != 0 { return }
        }
    }
    throw Failure.timedOut
}
