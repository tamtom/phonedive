import Foundation

/// A thread-safe flag. A planner attempt sets it when it emits its first text.
final class FailoverEmissionFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func mark() {
        lock.lock(); defer { lock.unlock() }
        value = true
    }

    var emitted: Bool {
        lock.lock(); defer { lock.unlock() }
        return value
    }
}

/// Remembers which candidate worked last, so the next turn of the same task skips a candidate that failed.
final class FailoverStartIndex: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var current: Int {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    func set(_ index: Int) {
        lock.lock(); defer { lock.unlock() }
        value = index
    }
}

/// The pure failover rule, free of any network type, so `swift test` can check it.
enum FailoverRunner {
    /// True when the error is a cancel. A cancel must never start a failover.
    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let url = error as? URLError, url.code == .cancelled { return true }
        return Task.isCancelled
    }

    /// The order of the candidates for one turn. It starts at `start` and then wraps to the first candidates.
    static func order(count: Int, start: Int) -> [Int] {
        guard count > 0 else { return [] }
        let s = min(max(start, 0), count - 1)
        return Array(s..<count) + Array(0..<s)
    }

    /// Runs `attempt` for each candidate in order until one finishes.
    /// A candidate that throws after it emitted text ends the run with that error, because a retry would repeat the output.
    /// A cancel ends the run with that error at once.
    /// Returns the index of the candidate that finished.
    @discardableResult
    static func run(
        order: [Int],
        attempt: (_ index: Int, _ flag: FailoverEmissionFlag) async throws -> Void,
        onFailover: (_ failed: Int, _ next: Int, _ error: Error) -> Void = { _, _, _ in }
    ) async throws -> Int {
        var lastError: Error = CancellationError()
        for (position, index) in order.enumerated() {
            let flag = FailoverEmissionFlag()
            do {
                try await attempt(index, flag)
                return index
            } catch {
                if isCancellation(error) || flag.emitted { throw error }
                lastError = error
                if position + 1 < order.count {
                    onFailover(index, order[position + 1], error)
                }
            }
        }
        throw lastError
    }
}
