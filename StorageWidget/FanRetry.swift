import Foundation

// A retry belongs to the current user request. It never survives quitting the app.
@MainActor
final class FanRetry {
    static let interval: Duration = .seconds(300)
    private var timer: Task<Void, Never>?
    private let wait: @Sendable (Duration) async throws -> Void

    init(wait: @escaping @Sendable (Duration) async throws -> Void = {
        try await Task.sleep(for: $0, tolerance: .seconds(1))
    }) {
        self.wait = wait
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
