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

public struct ProcessInvocation: Sendable {
    public let executableURL: URL
    public let arguments: [String]
    public let standardInput: Data?

    public init(executableURL: URL, arguments: [String], standardInput: Data? = nil) {
        self.executableURL = executableURL
        self.arguments = arguments
        self.standardInput = standardInput
    }
}

/// 两级 7zz 流水线的合并结果：上游的 stdout 直接作为下游 stdin，不落盘。
public struct ProcessPipelineResult: Sendable {
    public let first: ProcessResult
    public let second: ProcessResult

    /// 上游失败时以上游为准；否则以下游为准。
    public var exitCode: Int32 { first.exitCode != 0 ? first.exitCode : second.exitCode }
    public var standardErrorText: String { first.standardErrorText + "\n" + second.standardErrorText }
    public var standardOutputText: String { second.standardOutputText }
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
        process.standardInput = Self.makeStandardInput(standardInput)

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let processBox = ProcessBox(process)
        let capture = ProcessCapture()

        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = Self.readAvailableData(handle)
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
            let data = Self.readAvailableData(handle)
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

    /// 串联两个进程：上游 stdout 直接接到下游 stdin，全程不落盘。
    /// 上游的 stdout 由下游消费，因此只返回下游 stdout 与两侧 stderr 的合并结果。
    public func runPipeline(
        first: ProcessInvocation,
        second: ProcessInvocation,
        timeout: Duration = juanshuProcessTimeout,
        onStandardOutput: (@Sendable (Data) -> Bool)? = nil
    ) async throws -> ProcessPipelineResult {
        // 用 POSIX 裸 fd 建管道并设 FD_CLOEXEC：只有显式 dup2 到 std 描述符的 7zz 会持有写端，
        // 并行测试/其他子进程 exec 时不会继承写端，避免下游等不到 EOF 或读到空输入。
        var bridgeFDs = [Int32](repeating: 0, count: 2)
        guard Darwin.pipe(&bridgeFDs) == 0 else {
            throw ProcessRunnerError.launchFailed("无法创建归档流水线管道")
        }
        let bridgeReadFD = bridgeFDs[0]
        let bridgeWriteFD = bridgeFDs[1]
        _ = Darwin.fcntl(bridgeReadFD, F_SETFD, FD_CLOEXEC)
        _ = Darwin.fcntl(bridgeWriteFD, F_SETFD, FD_CLOEXEC)
        let bridgeWrite = FileHandle(fileDescriptor: bridgeWriteFD, closeOnDealloc: false)
        let bridgeRead = FileHandle(fileDescriptor: bridgeReadFD, closeOnDealloc: false)
        let firstStderr = Self.makeCLOEXCPipe()
        let secondStdout = Self.makeCLOEXCPipe()
        let secondStderr = Self.makeCLOEXCPipe()

        let firstProcess = Process()
        firstProcess.executableURL = first.executableURL
        firstProcess.arguments = first.arguments
        firstProcess.standardInput = Self.makeStandardInput(first.standardInput)
        firstProcess.standardOutput = bridgeWrite
        firstProcess.standardError = firstStderr

        let secondProcess = Process()
        secondProcess.executableURL = second.executableURL
        secondProcess.arguments = second.arguments
        secondProcess.standardInput = bridgeRead
        secondProcess.standardOutput = secondStdout
        secondProcess.standardError = secondStderr

        let firstBox = ProcessBox(firstProcess)
        let secondBox = ProcessBox(secondProcess)
        let firstCapture = ProcessCapture()
        let secondCapture = ProcessCapture()
        let coordinator = PipelineCoordinator()
        firstCapture.setOnFinished { coordinator.markDone() }
        secondCapture.setOnFinished { coordinator.markDone() }

        firstStderr.fileHandleForReading.readabilityHandler = { handle in
            let data = Self.readAvailableData(handle)
            if data.isEmpty {
                handle.readabilityHandler = nil
                firstCapture.markStandardErrorFinished()
            } else {
                firstCapture.appendStandardError(data)
            }
        }
        secondStdout.fileHandleForReading.readabilityHandler = { handle in
            let data = Self.readAvailableData(handle)
            if data.isEmpty {
                handle.readabilityHandler = nil
                secondCapture.markStandardOutputFinished()
            } else {
                if onStandardOutput?(data) == false {
                    handle.readabilityHandler = nil
                    secondCapture.markStandardOutputFinished()
                    firstBox.terminate()
                    secondBox.terminate()
                }
            }
        }
        secondStderr.fileHandleForReading.readabilityHandler = { handle in
            let data = Self.readAvailableData(handle)
            if data.isEmpty {
                handle.readabilityHandler = nil
                secondCapture.markStandardErrorFinished()
            } else {
                secondCapture.appendStandardError(data)
            }
        }
        firstProcess.terminationHandler = { finished in
            // 上游 stdout 直接流向子进程，父进程不消费；退出即视为 stdout 结束。
            // stderr 仍由 readabilityHandler 读到 EOF，避免提前收尾丢错误文本。
            firstCapture.markStandardOutputFinished()
            firstCapture.markTerminated(exitCode: finished.terminationStatus)
        }
        secondProcess.terminationHandler = { finished in
            // 必须由 readabilityHandler 收到 EOF 后再标记 stdout/stderr 完成，
            // 否则子进程刚退出时管道里的残余数据会被清空 handler 丢掉。
            secondCapture.markTerminated(exitCode: finished.terminationStatus)
        }

        var firstStarted = false
        do {
            try firstProcess.run()
            firstStarted = true
            try secondProcess.run()
            // 两侧均已 dup 所需 fd，父进程关闭自己的读写端，确保上游退出后下游必定收到 EOF。
            Darwin.close(bridgeWriteFD)
            Darwin.close(bridgeReadFD)
        } catch {
            if firstStarted { firstBox.terminate() }
            secondBox.terminate()
            Darwin.close(bridgeWriteFD)
            Darwin.close(bridgeReadFD)
            firstStderr.fileHandleForReading.readabilityHandler = nil
            secondStdout.fileHandleForReading.readabilityHandler = nil
            secondStderr.fileHandleForReading.readabilityHandler = nil
            throw ProcessRunnerError.launchFailed(error.localizedDescription)
        }

        let deadline = ContinuousClock.now + timeout
        let timeoutTask = Task {
            try? await Task.sleep(until: deadline)
            guard !coordinator.isDone else { return }
            coordinator.markTimedOut()
            firstBox.terminate()
            secondBox.terminate()
        }

        do {
            try await withTaskCancellationHandler {
                try await coordinator.wait()
            } onCancel: {
                firstBox.terminate()
                secondBox.terminate()
            }
        } catch {
            timeoutTask.cancel()
            firstStderr.fileHandleForReading.readabilityHandler = nil
            secondStdout.fileHandleForReading.readabilityHandler = nil
            secondStderr.fileHandleForReading.readabilityHandler = nil
            throw error
        }
        timeoutTask.cancel()
        firstStderr.fileHandleForReading.readabilityHandler = nil
        secondStdout.fileHandleForReading.readabilityHandler = nil
        secondStderr.fileHandleForReading.readabilityHandler = nil
        if coordinator.didTimeOut {
            throw ProcessRunnerError.timedOut(first.arguments.first ?? "7zz")
        }
        guard let firstResult = firstCapture.result, let secondResult = secondCapture.result else {
            throw ProcessRunnerError.launchFailed("归档流水线未返回结果")
        }
        return ProcessPipelineResult(first: firstResult, second: secondResult)
    }

    /// 直接读裸 fd：readabilityHandler 被置 nil 后仍可能有已排队的 GCD 回调，
    /// 此时 Pipe 可能已释放并关闭 fd；FileHandle.availableData 会抛 NSException，
    /// 而 Darwin.read 仅在 EBADF 时返回 -1，可按 EOF 安全收尾。
    private static func readAvailableData(_ handle: FileHandle) -> Data {
        let fd = handle.fileDescriptor
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var count: ssize_t = -1
        repeat {
            count = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress, raw.count)
            }
        } while count < 0 && errno == EINTR
        guard count > 0 else { return Data() }
        return Data(buffer[0..<count])
    }

    private static func makeStandardInput(_ data: Data?) -> Any {
        guard let data else { return FileHandle.nullDevice }
        let pipe = Pipe()
        pipe.fileHandleForWriting.write(data)
        try? pipe.fileHandleForWriting.close()
        return pipe
    }

    private static func makeCLOEXCPipe() -> Pipe {
        let pipe = Pipe()
        _ = Darwin.fcntl(pipe.fileHandleForReading.fileDescriptor, F_SETFD, FD_CLOEXEC)
        _ = Darwin.fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
        return pipe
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

private final class PipelineCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    private var remaining = 2
    private var continuation: CheckedContinuation<Void, Error>?
    private var timedOut = false

    var isDone: Bool {
        lock.lock()
        defer { lock.unlock() }
        return remaining == 0
    }

    var didTimeOut: Bool {
        lock.lock()
        defer { lock.unlock() }
        return timedOut
    }

    func wait() async throws {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if remaining == 0 {
                lock.unlock()
                continuation.resume()
                return
            }
            self.continuation = continuation
            lock.unlock()
        }
    }

    func markDone() {
        lock.lock()
        remaining -= 1
        let finished = remaining == 0
        let continuation = finished ? self.continuation : nil
        if finished { self.continuation = nil }
        lock.unlock()
        continuation?.resume()
    }

    func markTimedOut() {
        lock.lock()
        timedOut = true
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume()
    }
}

private final class ProcessCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<ProcessResult, Error>?
    private var onFinished: (@Sendable () -> Void)?
    private(set) var result: ProcessResult?
    private var standardOutput = Data()
    private var standardError = Data()
    private var standardOutputFinished = false
    private var standardErrorFinished = false
    private var terminated = false
    private var exitCode: Int32 = 0
    private var timedOut = false

    func setOnFinished(_ handler: @escaping @Sendable () -> Void) {
        lock.lock()
        onFinished = handler
        lock.unlock()
        finishIfReady()
    }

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
        // 进程可能在 continuation 注册完成前就已退出并产出 result；
        // 此时 finishIfReady 已经跑过，直接补发结果，避免 continuation 永久悬挂。
        if let result {
            lock.unlock()
            continuation.resume(returning: result)
            return
        }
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
        guard terminated, result == nil else {
            lock.unlock()
            return
        }
        let finishedResult = ProcessResult(
            exitCode: exitCode,
            standardOutput: standardOutput,
            standardError: standardError
        )
        result = finishedResult
        let continuation = self.continuation
        self.continuation = nil
        let onFinished = self.onFinished
        self.onFinished = nil
        lock.unlock()
        continuation?.resume(returning: finishedResult)
        onFinished?()
    }

    private func finishIfReady() {
        lock.lock()
        guard terminated, standardOutputFinished, standardErrorFinished, result == nil else {
            lock.unlock()
            return
        }
        let finishedResult = ProcessResult(
            exitCode: exitCode,
            standardOutput: standardOutput,
            standardError: standardError
        )
        result = finishedResult
        let continuation = self.continuation
        self.continuation = nil
        let onFinished = self.onFinished
        self.onFinished = nil
        lock.unlock()
        continuation?.resume(returning: finishedResult)
        onFinished?()
    }
}
