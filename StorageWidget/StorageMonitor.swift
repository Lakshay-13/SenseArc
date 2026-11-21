import AppKit
import Combine
import DiskArbitration

@MainActor
final class StorageMonitor: ObservableObject {
    struct Reading: Equatable {
        var drives: [Drive] = []
        var status: Status = .loading
    }

    enum Status {
        case loading
        case ready
        case unavailable
    }

    @Published private(set) var reading = Reading()

    private var pendingScan: Task<Void, Never>?
    private var isScanning = false
    private var needsScan = false
    private var session: DASession?

    func start() {
        if let session = DASessionCreate(kCFAllocatorDefault) {
            let context = Unmanaged.passUnretained(self).toOpaque()
            let callback: DADiskAppearedCallback = { _, context in
                guard let context else { return }
                let monitor = Unmanaged<StorageMonitor>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { monitor.scheduleScan() }
            }
            let wholeDisks = [kDADiskDescriptionMediaWholeKey as String: true] as CFDictionary
            DARegisterDiskAppearedCallback(session, wholeDisks, callback, context)
            DARegisterDiskDisappearedCallback(session, wholeDisks, callback, context)
            DASessionScheduleWithRunLoop(session, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            self.session = session
        }
        scanNow()
    }

    func stop() {
        if let session {
            DASessionUnscheduleFromRunLoop(session, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            self.session = nil
        }
        pendingScan?.cancel()
        needsScan = false
    }

    func scheduleScan() {
        pendingScan?.cancel()
        pendingScan = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.scanNow()
        }
    }

    func scanNow() {
        guard !isScanning else {
            needsScan = true
            return
        }
        isScanning = true

        Task {
            let result = await Task.detached(priority: .utility) { Result { try DriveScanner.scan() } }.value
            isScanning = false
            let next: Reading = switch result {
            case .success(let drives): Reading(drives: drives, status: .ready)
            case .failure: Reading(drives: reading.drives, status: .unavailable)
            }
            if next != reading { reading = next }
            if needsScan {
                needsScan = false
                scanNow()
            }
        }
    }
}
