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

    public var errorDescription: String? {
        switch self {
        case .launchFailed(let message): "无法启动归档引擎：\(message)"
        }
    }
}

public actor ProcessRunner {
    public init() {}

    public func run(
        executableURL: URL,
        arguments: [String],
        standardInput: Data? = nil,
        captureStandardOutput: Bool = true,
        currentDirectoryURL: URL? = nil,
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
            processBox.configureProcessGroup()
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            throw ProcessRunnerError.launchFailed(error.localizedDescription)
        }

        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                capture.setContinuation(continuation)
            }
        } onCancel: {
            processBox.terminate()
        }
        processBox.forceTerminateGroup()
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        return result
    }
}

private final class ProcessBox: @unchecked Sendable {
    let process: Process
    private let lock = NSLock()
    private var terminationRequested = false
    private var processGroup: Int32?

    init(_ process: Process) { self.process = process }

    func configureProcessGroup() {
        let processIdentifier = process.processIdentifier
        lock.lock()
        processGroup = setpgid(processIdentifier, processIdentifier) == 0 ? -processIdentifier : nil
        lock.unlock()
    }

    func terminate() {
        lock.lock()
        guard !terminationRequested else {
            lock.unlock()
            return
        }
        terminationRequested = true
        let processIdentifier = process.processIdentifier
        let processGroup = self.processGroup
        lock.unlock()

        kill(processGroup ?? processIdentifier, SIGTERM)
        Task {
            try? await Task.sleep(for: .seconds(2))
            if let processGroup {
                kill(processGroup, SIGKILL)
            } else {
                self.forceKillIfRunning(processIdentifier: processIdentifier)
            }
        }
    }

    func forceTerminateGroup() {
        lock.lock()
        let processGroup = self.processGroup
        lock.unlock()
        if let processGroup { kill(processGroup, SIGKILL) }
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
        standardError.append(data)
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
