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

/// 解析 7zz `-bsp1` 的进度输出。
///
/// 7zz 的进度字段形如 `  8% 1 - src/data1.bin`，字段之间用退格/空格擦除重绘。
/// 旧实现把缓冲区里的所有数字都当作百分比，文件名（如 `data99.bin`）或序号会让
/// 进度提前跳到 99%/100%，UTF-8 截断时还会停滞。这里按字节流状态机只识别
/// 位于行首/擦除后的 `NN%` 字段，且不依赖整段 UTF-8 解码。
public final class SevenZipProgressParser: @unchecked Sendable {
    private let lock = NSLock()
    private var fraction: Double = 0
    private var atFieldStart = true
    private var digits = 0
    private var value = 0

    public init() {}

    public func consume(_ data: Data) -> Double {
        lock.lock()
        defer { lock.unlock() }
        for byte in data {
            switch byte {
            case 0x08, 0x0D, 0x0A: // \b、\r、\n：光标回到行首，重置字段状态
                atFieldStart = true
                digits = 0
                value = 0
            case 0x20, 0x09: // 前导空格允许；数字后的空格说明它不是百分比
                if digits != 0 || !atFieldStart {
                    atFieldStart = false
                    digits = 0
                    value = 0
                }
            case 0x30...0x39: // 0-9
                guard atFieldStart, digits >= 0 else { continue }
                digits += 1
                if digits > 3 {
                    digits = -1
                    value = 0
                    continue
                }
                value = value * 10 + Int(byte - 0x30)
                if value > 100 {
                    digits = -1
                    value = 0
                }
            case 0x25: // %
                if atFieldStart, digits > 0, value <= 100 {
                    fraction = max(fraction, Double(value) / 100)
                }
                atFieldStart = false
                digits = 0
                value = 0
            default:
                atFieldStart = false
                digits = 0
                value = 0
            }
        }
        return fraction
    }
}
