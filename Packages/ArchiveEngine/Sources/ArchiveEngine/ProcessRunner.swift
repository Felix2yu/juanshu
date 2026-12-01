import Darwin
import Foundation

public struct ProcessResult: Sendable {
    public let exitCode: Int32
    public let standardOutput: Data
    public let standardError: Data

    public init(exitCode: Int32, standardOutput: Data, standardError: Data) {
        self.exitCode = exitCode
        self.standardOutput = standardOutput
        self.standardError = standardError
    }

    public var standardOutputText: String {
        String(decoding: standardOutput, as: UTF8.self)
    }

    public var standardErrorText: String {
        String(decoding: standardError, as: UTF8.self)
    }
}

public enum ProcessRunnerError: LocalizedError, Sendable {
    case launchFailed(String)
    case timedOut(String)

    public var errorDescription: String? {
        switch self {
        case .launchFailed(let message): "无法启动归档引擎：\(message)"
        case .timedOut(let message): "归档引擎处理超时：\(message)"
        }
    }
}

/// 单次子进程的最长执行时间。避免在坏盘 / 网络卷上永久挂起。
public let juanshuProcessTimeout: Duration = .seconds(900)

public actor ProcessRunner {
    public init() {}

    public func run(
        executableURL: URL,
        arguments: [String],
        standardInput: Data? = nil,
        captureStandardOutput: Bool = true,
        currentDirectoryURL: URL? = nil,
        timeout: Duration = juanshuProcessTimeout,
        onStandardOutput: (@Sendable (Data) -> Bool)? = nil
    ) async throws -> ProcessResult {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectoryURL
        process.standardInput = standardInput.map { data -> Any in
            let pipe = Pipe()
            pipe.fileHandleForWriting.write(data)
            try? pipe.fileHandleForWriting.close()
            return pipe
        } ?? FileHandle.nullDevice

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let processBox = ProcessBox(process)
        let capture = ProcessCapture()

        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                capture.markStandardOutputFinished()
            } else {
                if captureStandardOutput { capture.appendStandardOutput(data) }
                if onStandardOutput?(data) == false {
                    handle.readabilityHandler = nil
                    capture.markStandardOutputFinished()
                    processBox.terminate()
                }
            }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                capture.markStandardErrorFinished()
            } else {
                capture.appendStandardError(data)
            }
        }
        process.terminationHandler = { finishedProcess in
            capture.markTerminated(exitCode: finishedProcess.terminationStatus)
        }

        do {
            try process.run()
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            throw ProcessRunnerError.launchFailed(error.localizedDescription)
        }

        // 超时与取消都必须真正走到 terminationHandler 收尾后再返回，
        // 否则调用方会以为已经结束，而子进程可能还在写文件。
        let deadline = ContinuousClock.now + timeout
        let timeoutTask = Task {
            try? await Task.sleep(until: deadline)
            // sleep 被取消时 Task.sleep 抛错，不会走到这里；但进程可能刚刚正常
            // 结束、terminationHandler 尚未触发超时任务的取消，需再确认一次。
            guard !capture.isTerminated else { return }
            capture.markTimedOut()
            processBox.terminate()
        }

        let result: ProcessResult
        do {
            result = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    capture.setContinuation(continuation)
                }
            } onCancel: {
                processBox.terminate()
            }
        } catch {
            timeoutTask.cancel()
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            throw error
        }
        timeoutTask.cancel()
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        if capture.didTimeOut {
            throw ProcessRunnerError.timedOut(arguments.first ?? "7zz")
        }
        return result
    }
}

/// 7zz 自身不派生子进程，直接对主进程发信号即可完整终止，无需进程组。
private final class ProcessBox: @unchecked Sendable {
    private let process: Process
    private let lock = NSLock()
    private var terminationRequested = false

    init(_ process: Process) { self.process = process }

    func terminate() {
        lock.lock()
        guard !terminationRequested else {
            lock.unlock()
            return
        }
        terminationRequested = true
        let processIdentifier = process.processIdentifier
        lock.unlock()

        kill(processIdentifier, SIGTERM)
        Task {
            try? await Task.sleep(for: .seconds(2))
            self.forceKillIfRunning(processIdentifier: processIdentifier)
        }
    }

    private func forceKillIfRunning(processIdentifier: Int32) {
        lock.lock()
        let isRunning = process.isRunning
        lock.unlock()
        if isRunning { kill(processIdentifier, SIGKILL) }
    }
}

private final class ProcessCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<ProcessResult, Error>?
    private var standardOutput = Data()
    private var standardError = Data()
    private var standardOutputFinished = false
    private var standardErrorFinished = false
    private var terminated = false
    private var exitCode: Int32 = 0
    private var timedOut = false

    private(set) var didTimeOut: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return timedOut
        }
        set {
            lock.lock()
            timedOut = newValue
            lock.unlock()
        }
    }

    /// 进程已正常终止后，超时任务即便抢跑也不得标记超时。
    var isTerminated: Bool {
        lock.lock()
        defer { lock.unlock() }
        return terminated
    }

    func markTimedOut() { didTimeOut = true }

    func setContinuation(_ continuation: CheckedContinuation<ProcessResult, Error>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
        finishIfReady()
    }

    func appendStandardOutput(_ data: Data) {
        lock.lock()
        standardOutput.append(data)
        lock.unlock()
    }

    func appendStandardError(_ data: Data) {
        lock.lock()
        // 7zz 异常刷错时 stderr 可能无上限，限制保留量避免内存被撑爆。
        let limit = 1024 * 1024
        let remaining = limit - standardError.count
        if remaining > 0 {
            standardError.append(data.prefix(remaining))
        }
        lock.unlock()
    }

    func markStandardOutputFinished() {
        lock.lock()
        standardOutputFinished = true
        lock.unlock()
        finishIfReady()
    }

    func markStandardErrorFinished() {
        lock.lock()
        standardErrorFinished = true
        lock.unlock()
        finishIfReady()
    }

    func markTerminated(exitCode: Int32) {
        lock.lock()
        self.exitCode = exitCode
        terminated = true
        lock.unlock()
        finishIfReady()
        Task {
            try? await Task.sleep(for: .seconds(5))
            self.finishAfterDrainTimeout()
        }
    }

    private func finishAfterDrainTimeout() {
        lock.lock()
        guard terminated, let continuation else {
            lock.unlock()
            return
        }
        self.continuation = nil
        let result = ProcessResult(
            exitCode: exitCode,
            standardOutput: standardOutput,
            standardError: standardError
        )
        lock.unlock()
        continuation.resume(returning: result)
    }

    private func finishIfReady() {
        lock.lock()
        guard terminated, standardOutputFinished, standardErrorFinished, let continuation else {
            lock.unlock()
            return
        }
        self.continuation = nil
        let result = ProcessResult(
            exitCode: exitCode,
            standardOutput: standardOutput,
            standardError: standardError
        )
        lock.unlock()
        continuation.resume(returning: result)
    }
}
