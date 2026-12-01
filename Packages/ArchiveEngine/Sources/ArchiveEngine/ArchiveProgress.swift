import Foundation
import ArchiveCore

public final class ArchiveProgressEstimator: @unchecked Sendable {
    private let lock = NSLock()
    private let startedAt = ContinuousClock.now
    private var lastFraction: Double = 0

    public init() {}

    public func update(_ fraction: Double) -> ArchiveProgress {
        lock.lock()
        let current = min(1, max(0, fraction))
        lastFraction = current
        let elapsed = startedAt.duration(to: .now)
        lock.unlock()
        let seconds = TimeInterval(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        let remaining: TimeInterval?
        if current >= 0.99 {
            remaining = 0
        } else if current > 0.005, seconds > 0.25 {
            remaining = max(0, seconds * (1 - current) / current)
        } else {
            remaining = nil
        }
        return ArchiveProgress(fractionCompleted: current, estimatedSecondsRemaining: remaining)
    }

    public func finish() -> ArchiveProgress {
        ArchiveProgress(fractionCompleted: 1, estimatedSecondsRemaining: 0)
    }
}

public final class SevenZipProgressParser: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var fraction: Double = 0

    public init() {}

    public func consume(_ data: Data) -> Double {
        lock.lock()
        defer { lock.unlock() }
        buffer.append(data)
        guard let text = String(data: buffer, encoding: .utf8) else { return fraction }
        let percentages = text.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.filter { $0 >= 0 && $0 <= 100 }
        if let latest = percentages.last {
            fraction = max(fraction, Double(latest) / 100)
        }
        if buffer.count > 4096 { buffer.removeSubrange(buffer.startIndex..<(buffer.count - 512)) }
        return fraction
    }
}
