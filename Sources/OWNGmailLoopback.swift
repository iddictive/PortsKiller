import Darwin
import Foundation

/// One OAuth response, on a kernel-assigned IPv4 loopback port. No service
/// registration, global binding, browser control, or request logging.
final class OWNGmailLoopback: @unchecked Sendable {
    enum Failure: Error, Equatable, Sendable {
        case unavailable, timedOut, cancelled, denied, invalidResponse, alreadyUsed
    }
    enum Callback: Equatable, Sendable {
        case code(String), denied
    }

    let port: UInt16
    var redirectURI: String { "http://127.0.0.1:\(port)/oauth/callback" }
    private let fd: Int32
    private let expectedState: String
    private let lock = NSLock()
    private var cancelled = false
    private var claimed = false

    init(state: String) throws {
        guard !state.isEmpty, state.utf8.count <= 128 else { throw Failure.invalidResponse }
        expectedState = state
        let socketFD = socket(AF_INET, SOCK_STREAM, 0)
        guard socketFD >= 0 else { throw Failure.unavailable }
        var keep = false
        defer { if !keep { close(socketFD) } }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(socketFD, 4) == 0,
              fcntl(socketFD, F_SETFL, O_NONBLOCK) == 0 else { throw Failure.unavailable }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let found = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socketFD, $0, &length) }
        }
        guard found == 0, address.sin_addr.s_addr == inet_addr("127.0.0.1"),
              UInt16(bigEndian: address.sin_port) > 0 else { throw Failure.unavailable }
        port = UInt16(bigEndian: address.sin_port)
        fd = socketFD
        keep = true
    }

    deinit { close(fd) }

    func cancel() { lock.withLock { cancelled = true } }
    private var isCancelled: Bool { lock.withLock { cancelled } }

    func receive(timeout: TimeInterval = 180) async throws -> String {
        guard lock.withLock({ if claimed { return false }; claimed = true; return true })
        else { throw Failure.alreadyUsed }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async { [self] in
                    do { continuation.resume(returning: try receiveBlocking(timeout: timeout)) }
                    catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { cancel() }
    }

    private func receiveBlocking(timeout: TimeInterval) throws -> String {
        let deadline = ProcessInfo.processInfo.systemUptime + min(max(timeout, 0.01), 180)
        var rejected = 0
        while ProcessInfo.processInfo.systemUptime < deadline {
            guard !isCancelled else { throw Failure.cancelled }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let result = poll(&pfd, 1, 50)
            if result < 0, errno == EINTR { continue }
            guard result >= 0 else { throw Failure.unavailable }
            guard result > 0 else { continue }
            let accepted = accept(fd, nil, nil)
            if accepted < 0, errno == EAGAIN || errno == EINTR { continue }
            guard accepted >= 0 else { throw Failure.unavailable }
            let callback = readConnection(accepted, deadline: deadline)
            close(accepted)
            guard !isCancelled else { throw Failure.cancelled }
            if let callback {
                switch callback {
                case .code(let code): return code
                case .denied: throw Failure.denied
                }
            }
            rejected += 1
            guard rejected < 8 else { throw Failure.invalidResponse }
        }
        throw Failure.timedOut
    }

    private func readConnection(_ client: Int32, deadline: TimeInterval) -> Callback? {
        guard fcntl(client, F_SETFL, O_NONBLOCK) == 0 else { return nil }
        var noSignal: Int32 = 1
        _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        let end = min(deadline, ProcessInfo.processInfo.systemUptime + 2)
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 2048)
        let boundary = Data([13,10,13,10])
        while ProcessInfo.processInfo.systemUptime < end, !isCancelled, data.count < 8192 {
            var pfd = pollfd(fd: client, events: Int16(POLLIN), revents: 0)
            let result = poll(&pfd, 1, 25)
            if result < 0 { if errno == EINTR { continue }; return nil }
            if result == 0 { continue }
            let count = buffer.withUnsafeMutableBytes { read(client, $0.baseAddress, min($0.count, 8192 - data.count)) }
            if count < 0 { if errno == EAGAIN || errno == EINTR { continue }; return nil }
            guard count > 0 else { return nil }
            data.append(contentsOf: buffer.prefix(count))
            if data.range(of: boundary) != nil {
                let callback = Self.parse(data, port: port, expectedState: expectedState)
                let status = callback == nil ? "400 Bad Request" : "200 OK"
                let body = callback == nil ? "Request rejected." : "Return to OWN to finish authorization."
                let reply = Data("HTTP/1.1 \(status)\r\nConnection: close\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8)
                _ = reply.withUnsafeBytes { send(client, $0.baseAddress, $0.count, 0) }
                return callback
            }
        }
        return nil
    }

    static func parse(_ data: Data, port: UInt16, expectedState: String) -> Callback? {
        guard data.count <= 8192, let request = String(data: data, encoding: .ascii),
              let boundary = request.range(of: "\r\n\r\n"), boundary.upperBound == request.endIndex else { return nil }
        let lines = request[..<boundary.lowerBound].components(separatedBy: "\r\n")
        guard let first = lines.first else { return nil }
        let parts = first.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "GET", parts[2] == "HTTP/1.1",
              parts[1].hasPrefix("/oauth/callback?"), parts[1].count <= 6000,
              parts[1].range(of: #"%(?![0-9A-Fa-f]{2})"#, options: .regularExpression) == nil,
              let components = URLComponents(string: String(parts[1])),
              components.path == "/oauth/callback", components.fragment == nil,
              components.host == nil, components.scheme == nil else { return nil }
        var headers = [String: String]()
        for line in lines.dropFirst() {
            guard let split = line.firstIndex(of: ":") else { return nil }
            let name = line[..<split].lowercased()
            let value = line[line.index(after: split)...].trimmingCharacters(in: .whitespaces)
            // Only routing/body headers need uniqueness. Chrome can repeat other headers.
            guard !name.isEmpty, !name.contains(" "), !name.contains("\t"), !value.contains("\r"), !value.contains("\n") else { return nil }
            if ["host", "content-length", "transfer-encoding"].contains(name) {
                guard headers[name] == nil else { return nil }
                headers[name] = value
            }
        }
        guard headers["host"] == "127.0.0.1:\(port)", headers["transfer-encoding"] == nil,
              headers["content-length"].map({ $0 == "0" }) ?? true else { return nil }
        var query = [String: String]()
        for item in components.queryItems ?? [] {
            guard let value = item.value, query[item.name] == nil else { return nil }
            query[item.name] = value
        }
        guard let state = query["state"], secureEqual(state, expectedState) else { return nil }
        if let error = query["error"], !error.isEmpty, query["code"] == nil { return .denied }
        guard query["error"] == nil, let code = query["code"], !code.isEmpty, code.utf8.count <= 2048,
              code.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        return .code(code)
    }

    private static func secureEqual(_ a: String, _ b: String) -> Bool {
        let left = Array(a.utf8), right = Array(b.utf8)
        guard left.count == right.count else { return false }
        return zip(left, right).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
