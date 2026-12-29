import Foundation

// One short-lived local connection. Only heartbeat bytes cross it. All settings
// are fixed before macOS asks the user to authorize the helper.
final class FanLink {
    let id: UUID
    private var listener: Int32 = -1
    private var peer: Int32 = -1
    var connected: Bool { peer >= 0 }
    private var path: String { "/private/tmp/diskarc-\(id.uuidString).sock" }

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
    func pulse(expectedUID: uid_t = 0) -> Bool {
        if listener >= 0 {
            peer = accept(listener, nil, nil)
            if peer < 0 { return errno == EAGAIN || errno == EINTR }
            guard configurePeer(uid: expectedUID) else { close(peer); peer = -1; return true }
            close(listener)
            listener = -1
            unlink(path)
        }
        var byte: UInt8 = 1
        return peer >= 0 && send(peer, &byte, 1, 0) == 1
    }

    func receive(timeout: Int32) -> Bool {
        var descriptor = pollfd(fd: peer, events: Int16(POLLIN), revents: 0)
        guard poll(&descriptor, 1, timeout) > 0, descriptor.revents == POLLIN else { return false }
        var bytes = [UInt8](repeating: 0, count: 32)
        return recv(peer, &bytes, bytes.count, 0) > 0
    }

    func disconnect() {
        if listener >= 0 { close(listener); listener = -1; unlink(path) }
        if peer >= 0 { close(peer); peer = -1 }
    }

    deinit { disconnect() }
}
