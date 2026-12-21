import Foundation

/// Visual-state progress & oscillation detector.
/// Replaces arbitrary global step caps (14) and blind 4-second duplicate command blocks:
/// - Unlimited steps for real multi-step workflows that keep making visual progress.
/// - Legitimate repeated identical commands (e.g. Calculator `7` -> `7`, consecutive `scroll down`) are ALLOWED
///   whenever the viewport pixels change between calls.
/// - Immediately catches true no-op stagnation (exact same command repeating on an unchanged viewport)
///   and 2-cycle oscillations (`H_A -> H_B -> H_A -> H_B`).
public struct LoopProgressGuard: Sendable {
    public enum Verdict: Equatable, Sendable {
        case allow
        case stagnantNoOp(repeats: Int, command: String)
        case oscillating(cycleLength: Int)
    }

    private struct StepRecord: Sendable {
        let beforeHash: UInt64
        let afterHash: UInt64
        let commandKey: String
        let visuallyChanged: Bool
    }

    private var history: [StepRecord] = []
    private let maxNoOpRepeats: Int

    public init(maxNoOpRepeats: Int = 2) {
        self.maxNoOpRepeats = max(1, maxNoOpRepeats)
    }

    public var stepCount: Int { history.count }

    public mutating func reset() {
        history.removeAll(keepingCapacity: true)
    }

    /// Normalize a command string for structural comparison (trims whitespace, lowercases verb, keeps exact args).
    public static func normalizeCommand(_ raw: String) -> String {
        raw.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
            .lowercased()
    }

    /// Check BEFORE executing a command on `currentHash` whether it is already a proven no-op loop.
    public func evaluateBefore(command raw: String, currentHash: UInt64) -> Verdict {
        let key = Self.normalizeCommand(raw)
        guard !key.isEmpty else { return .allow }

        // Count how many times this exact command ran on this exact unchanged screen hash with zero visual change.
        var noOpCount = 0
        for rec in history.reversed() {
            if rec.beforeHash == currentHash && rec.commandKey == key && !rec.visuallyChanged {
                noOpCount += 1
            } else if rec.visuallyChanged {
                break
            }
        }
        if noOpCount >= maxNoOpRepeats {
            return .stagnantNoOp(repeats: noOpCount, command: key)
        }
        return .allow
    }

    /// Record a completed command and check whether it produced stagnation or an A -> B -> A -> B oscillation.
    @discardableResult
    public mutating func recordAfter(
        command raw: String,
        beforeHash: UInt64,
        afterHash: UInt64,
        visuallyChanged: Bool
    ) -> Verdict {
        let key = Self.normalizeCommand(raw)
        history.append(StepRecord(
            beforeHash: beforeHash,
            afterHash: afterHash,
            commandKey: key,
            visuallyChanged: visuallyChanged
        ))
        if history.count > 80 { history.removeFirst(history.count - 80) }

        // 1. Check immediate repeated no-op on same screen
        let noOpTail = history.reversed().prefix {
            $0.beforeHash == beforeHash && $0.commandKey == key && !$0.visuallyChanged
        }.count
        if noOpTail >= maxNoOpRepeats {
            return .stagnantNoOp(repeats: noOpTail, command: key)
        }

        // 2. Check 2-cycle oscillation: last 4 steps ping-ponging H_A -> H_B -> H_A -> H_B
        if history.count >= 4 {
            let n = history.count
            let s1 = history[n - 4]
            let s2 = history[n - 3]
            let s3 = history[n - 2]
            let s4 = history[n - 1]
            let sameCycleHashes = (s1.beforeHash == s3.beforeHash) &&
                                  (s2.beforeHash == s4.beforeHash) &&
                                  (s1.afterHash == s3.afterHash) &&
                                  (s2.afterHash == s4.afterHash) &&
                                  (s1.beforeHash != s2.beforeHash)
            let sameCycleCmds = (s1.commandKey == s3.commandKey) && (s2.commandKey == s4.commandKey)
            if sameCycleHashes && sameCycleCmds {
                return .oscillating(cycleLength: 2)
            }
        }

        return .allow
    }
}
