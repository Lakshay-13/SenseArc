import Foundation
import OSLog

extension FanSnapshot {
    var diagnostics: String {
        func value(_ number: Double?) -> String {
            guard let number, number.isFinite else { return "missing" }
            return String(format: "%.1f", number)
        }
        let temperatures = ThermalSource.allCases.map {
            "\($0.rawValue)=\(value(reading.temperature(for: $0)))"
        }
        let speeds = fans.enumerated().map { index, fan in
            "fan\(index + 1)=\(value(fan.actual))/\(value(fan.target))RPM(mode=\(fan.mode))"
        }
        return (temperatures + ["cpuPeak=\(value(reading.cpuProbes?.highest))"] + speeds).joined(separator: " ")
    }
}

extension Duration {
    var logMilliseconds: Int64 {
        components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000
    }
}

extension FanStop {
    var isFault: Bool {
        switch self {
        case .stopped, .finished, .switching, .sleep, .idle: false
        default: true
        }
    }
}

// The helper never opens a user-owned file. It returns a summary of the final sample
// with the XPC reply and records the reason independently if the app has gone away.
struct FanReport: Codable, Sendable {
    let reason: FanStop
    let details: String

    init(_ reason: FanStop, details: String = "") {
        self.reason = reason
        self.details = details
    }

    var reply: String {
        guard let data = try? JSONEncoder().encode(self) else { return reason.rawValue }
        return String(decoding: data, as: UTF8.self)
    }

    static func decode(_ reply: String?) -> Self? {
        guard let reply else { return nil }
        if let reason = FanStop(rawValue: reply) { return Self(reason) }
        return try? JSONDecoder().decode(Self.self, from: Data(reply.utf8))
    }

    static let logger = Logger(subsystem: "local.desktop.StorageWidget", category: "FanControl")
}

#if !FAN_HELPER
// Faults only. Keep file I/O off the main-thread heartbeat.
struct FanLog: Sendable {
    static let shared = FanLog(directory: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/SenseArc", isDirectory: true))
    private let queue = DispatchQueue(label: "SenseArc.fan-log", qos: .utility)
    let file: URL
    let limit: Int

    init(directory: URL, limit: Int = 256 * 1024) {
        file = directory.appendingPathComponent("Fans.log")
        self.limit = limit
    }

    func record(_ fault: FanStop, _ details: @autoclosure () -> String) {
        guard fault.isFault else { return }
        let event = "reason=\(fault.rawValue) \(details())"
        let timestamp = Date.now
        queue.async {
            do {
                try append("\(timestamp.ISO8601Format()) \(event)\n")
            } catch {
                FanReport.logger.error("Could not save a fan event (\(error.localizedDescription, privacy: .private))")
            }
        }
    }

    func flush() { queue.sync {} }

    private func append(_ line: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let data = Data(line.utf8)
        if fm.fileExists(atPath: file.path) {
            // URL resource values can retain the old size across rapid writes and rotation.
            let attributes = try fm.attributesOfItem(atPath: file.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = attributes[.size] as? Int else { throw CocoaError(.fileWriteUnknown) }
            if size + data.count > limit {
                let previous = file.appendingPathExtension("1")
                if fm.fileExists(atPath: previous.path) { try fm.removeItem(at: previous) }
                try fm.moveItem(at: file, to: previous)
            }
        }
        let fd = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
    }
}
#endif
