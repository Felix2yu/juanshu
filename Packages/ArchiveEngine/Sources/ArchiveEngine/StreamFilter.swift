import Darwin
import Foundation
import ArchiveCore
import CStreamFilters

/// Swift 侧对 C 流式过滤器的薄封装：全程基于文件描述符，无中间落盘。
public enum StreamFilter {
    public static func prepareProcess() {
        _ = signal(SIGPIPE, SIG_IGN)
    }

    public static func compress(
        _ kind: StreamFilterKind,
        level: Int,
        inputFD: Int32,
        outputFD: Int32,
        progress: (@Sendable (UInt64) -> Bool)? = nil,
        shouldCancel: (@Sendable () -> Bool)? = nil
    ) throws {
        guard let algorithm = csfAlgorithm(kind) else { throw ArchiveError.unsupportedFormat }
        prepareProcess()
        let callbacks = StreamFilterCallbacks(progress: progress, shouldCancel: shouldCancel)
        let context = Unmanaged.passUnretained(callbacks).toOpaque()
        var errorBuffer = [CChar](repeating: 0, count: 256)
        let status = errorBuffer.withUnsafeMutableBufferPointer { buffer in
            CSFCompressStream(
                algorithm, Int32(level), inputFD, outputFD,
                csfProgress, csfCancel, context, buffer.baseAddress, buffer.count
            )
        }
        guard status == 0 else { throw ArchiveError.processFailed(-1, Self.errorMessage(errorBuffer)) }
    }

    public static func decompress(
        _ kind: StreamFilterKind,
        inputFD: Int32,
        outputFD: Int32,
        progress: (@Sendable (UInt64) -> Bool)? = nil,
        shouldCancel: (@Sendable () -> Bool)? = nil
    ) throws {
        guard let algorithm = csfAlgorithm(kind) else { throw ArchiveError.unsupportedFormat }
        prepareProcess()
        let callbacks = StreamFilterCallbacks(progress: progress, shouldCancel: shouldCancel)
        let context = Unmanaged.passUnretained(callbacks).toOpaque()
        var errorBuffer = [CChar](repeating: 0, count: 256)
        let status = errorBuffer.withUnsafeMutableBufferPointer { buffer in
            CSFDecompressStream(
                algorithm, inputFD, outputFD,
                csfProgress, csfCancel, context, buffer.baseAddress, buffer.count
            )
        }
        guard status == 0 else { throw ArchiveError.processFailed(-1, Self.errorMessage(errorBuffer)) }
    }

    private static func errorMessage(_ buffer: [CChar]) -> String {
        let bytes = buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func csfAlgorithm(_ kind: StreamFilterKind) -> CSFAlgorithm? {
        switch kind {
        case .zstd: CSFAlgorithmZstd
        case .lz4: CSFAlgorithmLz4
        case .brotli: CSFAlgorithmBrotli
        case .lzfse: CSFAlgorithmLzfse
        case .gzip, .bzip2, .xz: nil
        }
    }
}

private final class StreamFilterCallbacks: @unchecked Sendable {
    let progress: (@Sendable (UInt64) -> Bool)?
    let shouldCancel: (@Sendable () -> Bool)?

    init(progress: (@Sendable (UInt64) -> Bool)?, shouldCancel: (@Sendable () -> Bool)?) {
        self.progress = progress
        self.shouldCancel = shouldCancel
    }
}

private let csfProgress: CSFProgressCallback = { bytes, context in
    guard let context else { return 0 }
    let callbacks = Unmanaged<StreamFilterCallbacks>.fromOpaque(context).takeUnretainedValue()
    return callbacks.progress?(bytes) == false ? 1 : 0
}

private let csfCancel: CSFCheckCallback = { context in
    guard let context else { return 0 }
    let callbacks = Unmanaged<StreamFilterCallbacks>.fromOpaque(context).takeUnretainedValue()
    return callbacks.shouldCancel?() == true ? 1 : 0
}
