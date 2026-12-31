import Foundation

@objc(SenseArcFanProtocol)
protocol FanServiceProtocol {
    func perform(_ request: Data, reply: @escaping @Sendable (String) -> Void)
}

enum FanService {
    static let name = "local.desktop.StorageWidget.Fan"
    static let ready = "ready"

    // Pin both peers to the approved executables, even for local ad-hoc builds.
    static func requirement(for hash: String) -> String? {
        guard hash.utf8.count == 40, hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            return nil
        }
        return "cdhash H\"\(hash)\""
    }
}

enum FanCommand: Codable, Equatable {
    case ping
    // Keep the existing wire format. No mode accepts a nonzero session offset.
    case start(UUID, [Int], elapsed: Int = 0)
    case restore(UUID)

    static func decode(_ data: Data) -> FanCommand? {
        guard data.count <= 512,
              let command = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        if case let .start(_, arguments, elapsed) = command {
            guard elapsed == 0, FanPlan(arguments: arguments) != nil else { return nil }
        }
        return command
    }
}

// XPC authorizes the session. The authenticated main-thread heartbeat carries
// live edits. A mode change must end the current session and pass preflight again.
final class FanLink {
    let id: UUID
    private(set) var receivedPlan: FanPlan?
    private(set) var receiveFailure: FanStop?
    private var listener: Int32 = -1
    private var peer: Int32 = -1
    var connected: Bool { peer >= 0 }
    private var path: String { "/private/tmp/sensearc-\(id.uuidString).sock" }

    private func withAddress(_ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var address = sockaddr_un()
        let size = MemoryLayout<sockaddr_un>.size
        address.sun_len = UInt8(size)
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return -1 }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(size)) }
        }
    }

    init?() {
        id = UUID()
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        guard withAddress({ bind(fd, $0, $1) }) == 0 else { close(fd); return nil }
        listener = fd
        guard listen(fd, 1) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
            disconnect()
            return nil
        }
    }

    init?(id: UUID, appPID: pid_t, appUID: uid_t) {
        self.id = id
        peer = socket(AF_UNIX, SOCK_STREAM, 0)
        guard peer >= 0, withAddress({ connect(peer, $0, $1) }) == 0,
              configurePeer(uid: appUID, pid: appPID) else {
            disconnect()
            return nil
        }
    }

    private func configurePeer(uid: uid_t, pid: pid_t? = nil) -> Bool {
        var user: uid_t = 0, group: gid_t = 0
        var remote: pid_t = 0
        var size = socklen_t(MemoryLayout.size(ofValue: remote))
        var yes: Int32 = 1
        return getpeereid(peer, &user, &group) == 0 && uid == user
            && (pid == nil || (getsockopt(peer, SOL_LOCAL, LOCAL_PEERPID, &remote, &size) == 0 && remote == pid))
            && setsockopt(peer, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout.size(ofValue: yes))) == 0
            && fcntl(peer, F_SETFL, O_NONBLOCK) == 0
    }

    // Called from the app's main thread. A frozen app stops sending pulses.
    func pulse(plan: FanPlan? = nil, expectedUID: uid_t = 0) -> Bool {
        if listener >= 0 {
            peer = accept(listener, nil, nil)
            if peer < 0 { return errno == EAGAIN || errno == EINTR }
            guard configurePeer(uid: expectedUID) else { close(peer); peer = -1; return true }
            close(listener)
            listener = -1
            unlink(path)
        }
        guard peer >= 0, var data = try? JSONEncoder().encode(plan?.arguments ?? []) else { return false }
        data.append(10)
        return data.withUnsafeBytes { send(peer, $0.baseAddress, $0.count, 0) == $0.count }
    }

    func receive(timeout: Int32) -> Bool {
        receivedPlan = nil
        receiveFailure = .linkClosed
        guard peer >= 0 else { return false }
        var descriptor = pollfd(fd: peer, events: Int16(POLLIN), revents: 0)
        let deadline = ContinuousClock.now + .milliseconds(timeout)
        var buffer = Data()
        var bytes = [UInt8](repeating: 0, count: 512)
        // Stream reads can split or combine pulses. Bound the total wait and
        // drain queued edits together so old pulses cannot extend a session.
        repeat {
            let remaining = ContinuousClock.now.duration(to: deadline).components
            let ms = Int32(remaining.seconds * 1000 + remaining.attoseconds / 1_000_000_000_000_000)
            let ready = ms > 0 ? poll(&descriptor, 1, ms) : 0
            if ready == 0 { receiveFailure = .heartbeatTimeout; return false }
            guard ready > 0, descriptor.revents == POLLIN else { return false }
            let count = recv(peer, &bytes, bytes.count, 0)
            guard count > 0 else { return false }
            guard buffer.count + count <= 512 else { receiveFailure = .invalidHeartbeat; return false }
            buffer.append(contentsOf: bytes.prefix(count))
        } while buffer.last != 10
        receiveFailure = .invalidHeartbeat
        guard let latest = buffer.split(separator: 10).last,
              let arguments = try? JSONDecoder().decode([Int].self, from: latest) else { return false }
        if !arguments.isEmpty {
            guard let plan = FanPlan(arguments: arguments) else { return false }
            receivedPlan = plan
        }
        receiveFailure = nil
        return true
    }

    func disconnect() {
        if listener >= 0 { close(listener); listener = -1; unlink(path) }
        if peer >= 0 { close(peer); peer = -1 }
    }

    deinit { disconnect() }
}
