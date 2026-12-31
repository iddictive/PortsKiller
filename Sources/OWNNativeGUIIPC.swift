import CryptoKit
import Darwin
import Foundation
import Security

/// Future transport: a single length-prefixed request and response on an
/// owner-private AF_UNIX connection. This file opens no listener and has no
/// network/MCP route. It deliberately has no production fixture executor.
enum OWNNativeGUIIPCFailure: Error, Equatable, Sendable {
    case malformed, denied, busy, invalidScope, unavailable
}

struct OWNNativeGUIIPCPeer: Equatable, Sendable {
    let pid: pid_t
    let uid: uid_t
    let identity: ProcessIdentity

    /// Kernel identity from an already accepted Unix-domain socket. The caller
    /// must own that listening endpoint; client-provided UID/PID are never used.
    /// Same UID alone is insufficient: the one-use grant also pins exact peer
    /// PID/start identity, independently verified actor, and exact plan bytes.
    static func inspectAcceptedSocket(_ fd: Int32, privateSocket: URL) -> Self? {
        guard getuid() == geteuid(), privateSocket.isFileURL,
              privateSocket.standardizedFileURL.path == privateSocket.resolvingSymlinksInPath().path,
              PortsKillerStorage.isPrivateDirectory(privateSocket.deletingLastPathComponent()) else { return nil }
        var metadata = stat()
        guard lstat(privateSocket.path, &metadata) == 0,
              metadata.st_uid == getuid(), metadata.st_mode & S_IFMT == S_IFSOCK,
              metadata.st_mode & 0o777 == 0o600, metadata.st_nlink == 1 else { return nil }
        var local = sockaddr_un(), remote = sockaddr_un()
        var localLength = socklen_t(MemoryLayout<sockaddr_un>.size)
        var remoteLength = localLength
        let localResult = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &localLength) }
        }
        let remoteResult = withUnsafeMutablePointer(to: &remote) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(fd, $0, &remoteLength) }
        }
        guard localResult == 0, remoteResult == 0, local.sun_family == sa_family_t(AF_UNIX),
              remote.sun_family == sa_family_t(AF_UNIX) else { return nil }
        let localPath = withUnsafeBytes(of: &local.sun_path) { raw -> String? in
            String(bytes: raw.prefix(while: { $0 != 0 }), encoding: .utf8)
        }
        guard localPath == privateSocket.path else { return nil }
        var uid: uid_t = 0, gid: gid_t = 0, pid: pid_t = 0
        var pidLength = socklen_t(MemoryLayout<pid_t>.size)
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid(),
              getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &pidLength) == 0,
              pidLength == socklen_t(MemoryLayout<pid_t>.size), pid > 0,
              let identity = ProcessIdentityReader.read(pid: pid),
              identity.ownerUID == uid, identity.startTimeSeconds > 0,
              identity.startTimeMicroseconds < 1_000_000 else { return nil }
        return .init(pid: pid, uid: uid, identity: identity)
    }

    var isCurrentOwnerProcess: Bool {
        uid == getuid() && pid > 0 && identity.ownerUID == uid && identity.startTimeSeconds > 0
            && ProcessIdentityReader.read(pid: pid) == identity
    }
}

/// Supplied by a future trusted adapter *independently* of request JSON. This
/// must represent a current, owner-approved runtime/connector session.
struct OWNNativeGUIIPCActor: Equatable, Sendable {
    let deviceID: UUID
    let sessionID: String
    let actorAlias: String
    let peer: OWNNativeGUIIPCPeer
}

struct OWNNativeGUIIPCRequest: Equatable, Sendable {
    let deviceID: UUID
    let sessionID: String
    let leaseID: UUID
    let actorAlias: String
    /// Owner-generated single-use random capability. Never log or return it.
    let nonce: String
    let plan: Data
}

enum OWNNativeGUIIPCCodec {
    // 128 KiB existing plan + base64 overhead + bounded scalar envelope.
    static let maximumRequestBytes = 180_000
    static let maximumResponseBytes = 2048

    static func validAlias(_ value: String) -> Bool { hex(value, count: 24) }
    static func validNonce(_ value: String) -> Bool { hex(value, count: 64) }
    static func validSession(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128 &&
        value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0)
            || (97...122).contains($0) || [45,46,58,95].contains($0) }
    }
    private static func hex(_ value: String, count: Int) -> Bool {
        value.utf8.count == count && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    static func validID(_ id: UUID) -> Bool { id.uuidString != "00000000-0000-0000-0000-000000000000" }

    static func encode(_ request: OWNNativeGUIIPCRequest) throws -> Data {
        guard validID(request.deviceID), validID(request.leaseID), validSession(request.sessionID),
              validAlias(request.actorAlias), validNonce(request.nonce),
              (try? OWNAutomationPlanWire.decode(request.plan)) != nil else { throw OWNNativeGUIIPCFailure.malformed }
        let object: [String: Any] = [
            "version": 1, "device_id": request.deviceID.uuidString.lowercased(), "session_id": request.sessionID,
            "lease_id": request.leaseID.uuidString.lowercased(), "actor_alias": request.actorAlias,
            "nonce": request.nonce, "plan_b64": request.plan.base64EncodedString()
        ]
        // All admitted strings are ASCII scalar values with no JSON escapes.
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        guard data.count <= maximumRequestBytes else { throw OWNNativeGUIIPCFailure.malformed }
        return data
    }

    static func decode(_ bytes: Data) throws -> OWNNativeGUIIPCRequest {
        guard !bytes.isEmpty, bytes.count <= maximumRequestBytes else { throw OWNNativeGUIIPCFailure.malformed }
        var parser = ScalarObject(bytes: Array(bytes))
        let object = try parser.read()
        guard Set(object.keys) == ["version","device_id","session_id","lease_id","actor_alias","nonce","plan_b64"],
              object["version"] == .integer(1),
              case .string(let deviceText) = object["device_id"], let device = UUID(uuidString: deviceText),
              device.uuidString.lowercased() == deviceText, validID(device),
              case .string(let leaseText) = object["lease_id"], let lease = UUID(uuidString: leaseText),
              lease.uuidString.lowercased() == leaseText, validID(lease),
              case .string(let session) = object["session_id"], validSession(session),
              case .string(let alias) = object["actor_alias"], validAlias(alias),
              case .string(let nonce) = object["nonce"], validNonce(nonce),
              case .string(let base64) = object["plan_b64"],
              base64.utf8.count <= ((OWNAutomationPlanWire.maximumPayloadBytes + 2) / 3) * 4,
              let plan = Data(base64Encoded: base64), plan.base64EncodedString() == base64,
              (try? OWNAutomationPlanWire.decode(plan)) != nil else { throw OWNNativeGUIIPCFailure.malformed }
        return .init(deviceID: device, sessionID: session, leaseID: lease, actorAlias: alias, nonce: nonce, plan: plan)
    }

    /// Fixed 4-byte big-endian frame, exactly one bounded record; no trailing
    /// bytes or concatenated requests. Future socket reads must be deadline
    /// bounded before allocating the advertised body.
    static func frame(_ data: Data, maximum: Int = maximumRequestBytes) throws -> Data {
        guard !data.isEmpty, maximum > 0, maximum <= maximumRequestBytes, data.count <= maximum else {
            throw OWNNativeGUIIPCFailure.malformed
        }
        let count = UInt32(data.count)
        var output = Data([UInt8((count >> 24) & 255), UInt8((count >> 16) & 255),
                           UInt8((count >> 8) & 255), UInt8(count & 255)])
        output.append(data)
        return output
    }

    static func unframe(_ data: Data, maximum: Int = maximumRequestBytes) throws -> Data {
        guard maximum > 0, maximum <= maximumRequestBytes, data.count >= 5, data.count <= maximum + 4 else {
            throw OWNNativeGUIIPCFailure.malformed
        }
        let count = data.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard count > 0, count <= UInt32(maximum), Int(count) == data.count - 4 else {
            throw OWNNativeGUIIPCFailure.malformed
        }
        return Data(data.dropFirst(4))
    }

    // Foundation JSON parsing collapses duplicate keys. This narrow parser
    // admits only a flat ASCII object and the numeric protocol version;
    // escapes, unknown fields, duplicates and alternate scalar types fail closed.
    private enum Scalar: Equatable { case string(String), integer(Int) }
    private struct ScalarObject {
        let bytes: [UInt8]
        var index = 0
        private var next: UInt8? { index < bytes.count ? bytes[index] : nil }
        private mutating func whitespace() {
            while let c = next, [9,10,13,32].contains(c) { index += 1 }
        }
        private mutating func consume(_ byte: UInt8) -> Bool {
            whitespace()
            guard next == byte else { return false }
            index += 1
            return true
        }
        private mutating func string() throws -> String {
            guard consume(34) else { throw OWNNativeGUIIPCFailure.malformed }
            let start = index
            while let ch = next, ch != 34 {
                guard (32...126).contains(ch), ch != 92 else { throw OWNNativeGUIIPCFailure.malformed }
                index += 1
            }
            guard next == 34 else { throw OWNNativeGUIIPCFailure.malformed }
            let result = String(decoding: bytes[start..<index], as: UTF8.self)
            index += 1
            return result
        }
        mutating func read() throws -> [String: Scalar] {
            guard consume(123) else { throw OWNNativeGUIIPCFailure.malformed }
            var result: [String: Scalar] = [:]
            repeat {
                let key = try string()
                guard key.utf8.count <= 16, result[key] == nil, consume(58) else { throw OWNNativeGUIIPCFailure.malformed }
                whitespace()
                if next == 34 { result[key] = .string(try string()) }
                else {
                    guard next == 49 else { throw OWNNativeGUIIPCFailure.malformed }
                    index += 1; result[key] = .integer(1)
                }
                guard result.count <= 7 else { throw OWNNativeGUIIPCFailure.malformed }
            } while consume(44)
            guard consume(125) else { throw OWNNativeGUIIPCFailure.malformed }
            whitespace()
            guard index == bytes.count else { throw OWNNativeGUIIPCFailure.malformed }
            return result
        }
    }
}

struct OWNNativeGUIIPCResponse: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable { case completed, denied, busy, interrupted, uncertain }
    struct Summary: Codable, Equatable, Sendable {
        let steps: Int
        let observations: Int
        let actions: Int
        let finalRevision: String
        let elapsedMilliseconds: Int
    }
    let version: Int
    let status: Status
    let report: Summary?

    static func failure(_ status: Status) -> Self { .init(version: 1, status: status, report: nil) }
    static func completed(_ report: OWNAutomationReport) -> Self {
        guard (1...20).contains(report.completedSteps), (1...5000).contains(report.observationCount),
              (0...report.completedSteps).contains(report.performedActions),
              report.elapsedMilliseconds.isFinite, (0...60_000).contains(report.elapsedMilliseconds)
        else { return failure(.uncertain) }
        return .init(version: 1, status: .completed, report: .init(steps: report.completedSteps,
            observations: report.observationCount, actions: report.performedActions,
            finalRevision: String(report.finalRevision), elapsedMilliseconds: Int(report.elapsedMilliseconds.rounded())))
    }
    func framed() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try OWNNativeGUIIPCCodec.frame(encoder.encode(self), maximum: OWNNativeGUIIPCCodec.maximumResponseBytes)
    }
}

/// Must be implemented by the native owner-selected fixture controller, NOT
/// by a remote client or a generic selected lease. Current broker metadata
/// does not prove fixture provenance; therefore no production adapter exists.
/// The isolated mock can implement this contract for deterministic tests.
@MainActor
protocol OWNNativeGUIIPCFixtureExecutor: AnyObject {
    var currentDisposableFixtureLease: OWNNativeGUILease? { get }
    func executeDisposableFixture(plan: Data, leaseID: UUID) async throws -> OWNAutomationReport
    func interruptDisposableFixture(leaseID: UUID)
}

/// One exact, in-memory owner-issued request. No durable capability,
/// registration API, automatic retry, arbitrary GUI target, or remote route.
@MainActor
final class OWNNativeGUIIPCAuthorizer {
    private struct Binding {
        let actor: OWNNativeGUIIPCActor
        let leaseID: UUID
        let nonce: String
        let planHash: SHA256.Digest
        let activityStamp: [UInt32]
        let expiresAt: ContinuousClock.Instant
    }
    private let fixture: any OWNNativeGUIIPCFixtureExecutor
    private let gate: any OWNNativeGUISessionGate
    private var binding: Binding?
    private var flight: (id: UUID, lease: UUID, task: Task<OWNAutomationReport, Error>)?
    static let maximumBindingTTL: Duration = .seconds(10)

    init(fixture: any OWNNativeGUIIPCFixtureExecutor, gate: any OWNNativeGUISessionGate = OWNNativeGUISystemGate()) {
        self.fixture = fixture
        self.gate = gate
    }

    /// Owner action only; actor must already be independently registered and
    /// peer observed by the kernel. Owner approves the exact benign plan.
    func issueOwnerBinding(actor: OWNNativeGUIIPCActor, selectedLeaseID: UUID,
                           exactPlan: Data, ttl: Duration = .seconds(5)) throws -> OWNNativeGUIIPCRequest {
        guard flight == nil else { throw OWNNativeGUIIPCFailure.busy }
        binding = nil
        try gate.check()
        guard actor.peer.isCurrentOwnerProcess, OWNNativeGUIIPCCodec.validID(actor.deviceID),
              OWNNativeGUIIPCCodec.validSession(actor.sessionID), OWNNativeGUIIPCCodec.validAlias(actor.actorAlias),
              let lease = fixture.currentDisposableFixtureLease, lease.id == selectedLeaseID,
              OWNNativeGUIIPCCodec.validID(lease.id), (ContinuousClock.now < lease.expiresAt),
              ttl > .zero, ttl <= Self.maximumBindingTTL,
              Self.isFixturePlan(exactPlan, capabilities: lease.capabilities) else { throw OWNNativeGUIIPCFailure.invalidScope }
        var random = Data(count: 32)
        let status = random.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard status == errSecSuccess else { throw OWNNativeGUIIPCFailure.unavailable }
        let nonce = random.map { String(format: "%02x", $0) }.joined()
        let request = OWNNativeGUIIPCRequest(deviceID: actor.deviceID, sessionID: actor.sessionID,
            leaseID: lease.id, actorAlias: actor.actorAlias, nonce: nonce, plan: exactPlan)
        _ = try OWNNativeGUIIPCCodec.encode(request)
        binding = Binding(actor: actor, leaseID: lease.id, nonce: nonce,
            planHash: SHA256.hash(data: exactPlan), activityStamp: gate.physicalActivityStamp(),
            expiresAt: min(lease.expiresAt, ContinuousClock.now + ttl))
        return request
    }

    /// Trusted local adapter supplies a new authenticated actor/peer observation
    /// for this accepted FD. No actor/peer fields are taken from the plan.
    func handle(frame: Data, authenticatedActor: OWNNativeGUIIPCActor) async -> OWNNativeGUIIPCResponse {
        guard flight == nil else { return .failure(.busy) }
        guard let data = try? OWNNativeGUIIPCCodec.unframe(frame),
              let request = try? OWNNativeGUIIPCCodec.decode(data),
              let expected = binding else { return .failure(.denied) }
        guard ContinuousClock.now < expected.expiresAt else {
            binding = nil; return .failure(.denied)
        }
        guard authenticatedActor == expected.actor, authenticatedActor.peer.isCurrentOwnerProcess,
              request.deviceID == expected.actor.deviceID, request.sessionID == expected.actor.sessionID,
              request.actorAlias == expected.actor.actorAlias, request.leaseID == expected.leaseID,
              Self.equal(request.nonce, expected.nonce), SHA256.hash(data: request.plan) == expected.planHash
        else { return .failure(.denied) }
        // Consume before any validation of live UI or async mutation. A stale
        // lease, denied session, timeout, failure or uncertain action uses it up.
        binding = nil
        guard (try? gate.check()) != nil,
              gate.physicalActivityStamp() == expected.activityStamp,
              let lease = fixture.currentDisposableFixtureLease, lease.id == expected.leaseID,
              ContinuousClock.now < lease.expiresAt,
              Self.isFixturePlan(request.plan, capabilities: lease.capabilities),
              let decoded = try? OWNAutomationPlanWire.decode(request.plan) else { return .failure(.denied) }

        let id = UUID()
        let deadline = min(expected.expiresAt, lease.expiresAt, ContinuousClock.now + decoded.timeout)
        let task = Task { @MainActor in
            try Task.checkCancellation()
            try gate.check()
            guard ContinuousClock.now < deadline, gate.physicalActivityStamp() == expected.activityStamp,
                  authenticatedActor.peer.isCurrentOwnerProcess,
                  fixture.currentDisposableFixtureLease?.id == lease.id else { throw OWNNativeGUIIPCFailure.denied }
            return try await fixture.executeDisposableFixture(plan: request.plan, leaseID: lease.id)
        }
        flight = (id, lease.id, task)
        // No automatic retries. All three deadlines (one-shot binding, plan,
        // and owner fixture lease) remain in force during the operation.
        let monitor = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
                guard let self, self.flight?.id == id else { return }
                if task.isCancelled || ContinuousClock.now >= deadline || !authenticatedActor.peer.isCurrentOwnerProcess
                    || (try? self.gate.check()) == nil || self.gate.physicalActivityStamp() != expected.activityStamp
                    || self.fixture.currentDisposableFixtureLease?.id != lease.id {
                    task.cancel()
                    self.fixture.interruptDisposableFixture(leaseID: lease.id)
                    return
                }
            }
        }
        defer { monitor.cancel(); if flight?.id == id { flight = nil } }
        do {
            let report = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard !Task.isCancelled, !task.isCancelled, ContinuousClock.now < deadline,
                  authenticatedActor.peer.isCurrentOwnerProcess,
                  (try? gate.check()) != nil, gate.physicalActivityStamp() == expected.activityStamp,
                  fixture.currentDisposableFixtureLease?.id == lease.id
            else { return .failure(.interrupted) }
            return .completed(report)
        } catch {
            return .failure(task.isCancelled || error is CancellationError ? .interrupted : .uncertain)
        }
    }

    /// Local owner action only. An already-dispatched native write may have
    /// completed; its nonce is spent and no retry is implied.
    func revoke() {
        binding = nil
        if let flight { flight.task.cancel(); fixture.interruptDisposableFixture(leaseID: flight.lease) }
    }

    private static func equal(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x,y).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    /// Independent fixture-only wire restriction even if a future adapter
    /// accidentally hands us a broader owner lease. No arbitrary text or app.
    static func isFixturePlan(_ data: Data, capabilities: OWNNativeGUICapabilities) -> Bool {
        guard capabilities.contains(.observe), let decoded = try? OWNAutomationPlanWire.decode(data),
              decoded.timeout <= .seconds(5) else { return false }
        for step in decoded.steps {
            let selector: OWNAutomationSelector
            switch step {
            case .press(let s), .setText(let s, _), .waitFor(let s), .assertExists(let s), .assertValue(let s, _): selector = s
            }
            guard selector.id == nil, let role = selector.role, let label = selector.label else { return false }
            let input = role == "AXTextField" && label == "Input"
            let output = role == "AXStaticText" && label == "Output"
            let button = role == "AXButton" && ["Commit", "Reset"].contains(label)
            guard input || output || button else { return false }
            switch step {
            case .press:
                guard button, capabilities.contains(.press) else { return false }
            case .setText(_, let text):
                guard input, text == "fixture text", capabilities.contains(.setText) else { return false }
            case .assertValue(_, let value):
                guard (input && ["", "fixture text"].contains(value)) ||
                      (output && ["", "Committed: ", "Committed: fixture text"].contains(value)) else { return false }
            default: break
            }
        }
        return true
    }
}
