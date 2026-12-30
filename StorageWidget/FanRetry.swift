import Foundation

// A retry belongs to the current user request. It never survives quitting the app.
@MainActor
final class FanRetry {
    static let interval: Duration = .seconds(300)
    private var timer: Task<Void, Never>?
    private var manualStart: ContinuousClock.Instant?
    private let wait: @Sendable (Duration) async throws -> Void

    init(wait: @escaping @Sendable (Duration) async throws -> Void = {
        try await Task.sleep(for: $0, tolerance: .seconds(1))
    }) {
        self.wait = wait
    }

    // Only an explicit start or a mode switch grants a new Manual time budget.
    func begin(_ mode: FanPlan.Mode, now: ContinuousClock.Instant = .now) {
        cancel()
        manualStart = mode == .manual ? now : nil
    }

    func elapsed(at now: ContinuousClock.Instant = .now) -> Int {
        guard let manualStart else { return 0 }
        return max(0, Int(manualStart.duration(to: now).components.seconds))
    }

    func canSchedule(at now: ContinuousClock.Instant = .now) -> Bool {
        guard let manualStart, let limit = FanPlan(mode: .manual).duration else { return true }
        return now + Self.interval < manualStart + .seconds(limit)
    }

    func schedule(_ action: @escaping @MainActor () -> Void) {
        cancel()
        timer = Task { [wait] in
            do { try await wait(Self.interval) } catch { return }
            guard !Task.isCancelled else { return }
            action()
        }
    }

    func cancel() {
        timer?.cancel()
        timer = nil
    }

    deinit { timer?.cancel() }
}
