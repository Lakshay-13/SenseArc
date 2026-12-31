import Foundation

// A retry belongs to the current user request. It never survives quitting the app.
@MainActor
final class FanRetry {
    private var timer: Task<Void, Never>?
    private let wait: @Sendable (Duration) async throws -> Void

    init(wait: @escaping @Sendable (Duration) async throws -> Void = {
        try await Task.sleep(for: $0, tolerance: .milliseconds(100))
    }) {
        self.wait = wait
    }

    @discardableResult
    func schedule(after reason: FanStop, automatic: Bool, _ action: @escaping @MainActor () -> Void) -> Date {
        cancel()
        // Only shorten the wait after a timing fault and a verified handoff.
        let timingFault = reason == .loopDelayed || reason == .heartbeatTimeout
        let interval: Duration = automatic && timingFault ? .seconds(15) : .seconds(300)
        let next = Date.now.addingTimeInterval(TimeInterval(interval.components.seconds))
        timer = Task { [wait] in
            do { try await wait(interval) } catch { return }
            guard !Task.isCancelled else { return }
            action()
        }
        return next
    }

    func cancel() {
        timer?.cancel()
        timer = nil
    }

    deinit { timer?.cancel() }
}
