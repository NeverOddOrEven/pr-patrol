import Foundation
import Synchronization

public struct ProcessSpec: Sendable {
    /// Must be an absolute path; nothing is looked up or passed through a shell.
    public var executable: String
    public var arguments: [String]
    public var environment: [String: String]
    public var currentDirectory: URL?
    public var input: Data?

    public init(
        executable: String,
        arguments: [String] = [],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        currentDirectory: URL? = nil,
        input: Data? = nil
    ) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.currentDirectory = currentDirectory
        self.input = input
    }
}

public struct ProcessResult: Sendable {
    /// The exit status, or 128 plus the signal number.
    public var status: Int32
    public var standardOutput: Data
    public var standardError: Data
    public var timedOut: Bool

    public var succeeded: Bool { status == 0 && !timedOut }
    public var outputText: String { String(decoding: standardOutput, as: UTF8.self) }
    public var errorText: String { String(decoding: standardError, as: UTF8.self) }
}

public struct ProcessFailure: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
}

public enum ProcessGroup {
    private static let unfinished = Mutex<Set<pid_t>>([])
    /// The leaders of spawned processes that haven't exited.
    private static let running = Mutex<Set<pid_t>>([])

    fileprivate static func started(_ leader: pid_t) {
        running.withLock { _ = $0.insert(leader) }
    }

    fileprivate static func exited(_ leader: pid_t) {
        running.withLock { _ = $0.remove(leader) }
    }

    static func isRunning(_ leader: pid_t) -> Bool {
        running.withLock { $0.contains(leader) }
    }

    /// SIGTERM to the group, then SIGKILL to whatever is left of it after the grace period.
    /// The leader going isn't enough: something it started may ignore SIGTERM.
    /// - Returns: A task that finishes once nothing is left to signal.
    public static func end(_ leader: pid_t, grace: Duration = .seconds(10)) -> Task<Void, Never> {
        unfinished.withLock { _ = $0.insert(leader) }
        kill(-leader, SIGTERM)
        return Task.detached {
            defer { unfinished.withLock { _ = $0.remove(leader) } }
            let deadline = ContinuousClock.now + grace
            while ContinuousClock.now < deadline {
                // A group id isn't reused while any member remains, so stop as soon as none does.
                if kill(-leader, 0) == -1, errno == ESRCH { return }
                try? await Task.sleep(for: .milliseconds(50))
            }
            kill(-leader, SIGKILL)
        }
    }

    /// For the moment of quitting, when grace periods still running won't get to finish.
    public static func killUnfinished() {
        unfinished.withLock { for leader in $0 { kill(-leader, SIGKILL) } }
    }

    /// For the moment of quitting: nothing spawned may outlive the app, and a first clone can
    /// run for an hour with nobody left to wait for it.
    public static func killAll() {
        killUnfinished()
        running.withLock { for leader in $0 { kill(-leader, SIGKILL) } }
    }
}

/// A child process that leads its own process group.
public final class SpawnedProcess: @unchecked Sendable {
    public let pid: pid_t
    // Guards every mutable property below.
    private let queue = DispatchQueue(label: "dev.prpatrol.process")
    private var sources: [Int32: any DispatchSourceRead] = [:]
    private var exitStatus: Int32?
    private var finalStatus: Int32?
    private var waiters: [CheckedContinuation<Int32, Never>] = []

    public enum Stream: Sendable { case output, error }

    fileprivate init(pid: pid_t, journaled: Bool, output: Int32, error: Int32, onData: @escaping @Sendable (Stream, Data) -> Void) {
        self.pid = pid
        ProcessGroup.started(pid)
        if journaled { ProcessJournal.note(leader: pid) }
        queue.sync {
            watch(output, .output, onData)
            watch(error, .error, onData)
        }
        Thread.detachNewThread { [self] in
            var status: Int32 = 0
            while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
            // Once reaped, the id can be given to another process.
            ProcessGroup.exited(pid)
            if journaled { ProcessJournal.forget(leader: pid) }
            let code = status & 0x7f == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
            queue.async { [self] in
                exitStatus = code
                finishIfDone()
                // A grandchild can hold the pipes open after the child has gone.
                queue.asyncAfter(deadline: .now() + 2) { [self] in
                    for source in sources.values { source.cancel() }
                    sources = [:]
                    finishIfDone()
                }
            }
        }
    }

    private func watch(_ descriptor: Int32, _ stream: Stream, _ onData: @escaping @Sendable (Stream, Data) -> Void) {
        _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { [weak self] in
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let count = read(descriptor, &buffer, buffer.count)
                if count > 0 {
                    onData(stream, Data(buffer[0..<count]))
                } else if count == 0 {
                    self?.close(descriptor)
                    return
                } else {
                    return
                }
            }
        }
        source.setCancelHandler { Darwin.close(descriptor) }
        sources[descriptor] = source
        source.resume()
    }

    private func close(_ descriptor: Int32) {
        sources.removeValue(forKey: descriptor)?.cancel()
        finishIfDone()
    }

    private func finishIfDone() {
        guard finalStatus == nil, let exitStatus, sources.isEmpty else { return }
        finalStatus = exitStatus
        for waiter in waiters { waiter.resume(returning: exitStatus) }
        waiters = []
    }

    public func wait() async -> Int32 {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                if let finalStatus {
                    continuation.resume(returning: finalStatus)
                } else {
                    waiters.append(continuation)
                }
            }
        }
    }

    public var hasFinished: Bool { queue.sync { finalStatus != nil } }

    /// Ends the whole group. Nil if the process has already finished.
    @discardableResult
    public func terminate(grace: Duration = .seconds(10)) -> Task<Void, Never>? {
        guard !hasFinished else { return nil }
        return ProcessGroup.end(pid, grace: grace)
    }
}

public protocol ProcessRunning: Sendable {
    func run(_ spec: ProcessSpec, timeout: Duration?) async throws -> ProcessResult
}

public struct SystemProcessRunner: ProcessRunning {
    public init() {}

    /// - Parameter journaled: Whether to note it in the `ProcessJournal`, so that a crash that leaves it running is
    ///   put right at the next start. For what can run long, such as an agent.
    public func spawn(
        _ spec: ProcessSpec,
        journaled: Bool = false,
        onData: @escaping @Sendable (SpawnedProcess.Stream, Data) -> Void
    ) throws -> SpawnedProcess {
        guard spec.executable.hasPrefix("/") else {
            throw ProcessFailure(message: "\(spec.executable) is not an absolute path.")
        }
        var inputPipe: [Int32] = [-1, -1]
        var outputPipe: [Int32] = [-1, -1]
        var errorPipe: [Int32] = [-1, -1]
        guard pipe(&inputPipe) == 0, pipe(&outputPipe) == 0, pipe(&errorPipe) == 0 else {
            throw ProcessFailure(message: "Could not create pipes.")
        }
        for descriptor in inputPipe + outputPipe + errorPipe { _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC) }
        _ = fcntl(inputPipe[1], F_SETNOSIGPIPE, 1)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, inputPipe[0], 0)
        posix_spawn_file_actions_adddup2(&actions, outputPipe[1], 1)
        posix_spawn_file_actions_adddup2(&actions, errorPipe[1], 2)
        // Spawning fails if the directory can't be entered, so a child never runs somewhere else.
        if let directory = spec.currentDirectory {
            posix_spawn_file_actions_addchdir(&actions, directory.path)
        }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var defaults = sigset_t()
        sigfillset(&defaults)
        var mask = sigset_t()
        sigemptyset(&mask)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setsigmask(&attributes, &mask)
        posix_spawnattr_setpgroup(&attributes, 0)
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        posix_spawnattr_setflags(&attributes, Int16(flags))

        let argv: [UnsafeMutablePointer<CChar>?] = ([spec.executable] + spec.arguments).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = spec.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }

        var pid: pid_t = 0
        let result = posix_spawn(&pid, spec.executable, &actions, &attributes, argv, envp)
        Darwin.close(inputPipe[0])
        Darwin.close(outputPipe[1])
        Darwin.close(errorPipe[1])
        guard result == 0 else {
            Darwin.close(inputPipe[1])
            Darwin.close(outputPipe[0])
            Darwin.close(errorPipe[0])
            throw ProcessFailure(message: "Could not start \(spec.executable): \(String(cString: strerror(result)))")
        }

        let process = SpawnedProcess(pid: pid, journaled: journaled, output: outputPipe[0], error: errorPipe[0], onData: onData)
        let writer = inputPipe[1]
        let input = spec.input
        DispatchQueue.global().async {
            let handle = FileHandle(fileDescriptor: writer, closeOnDealloc: true)
            if let input { try? handle.write(contentsOf: input) }
        }
        return process
    }

    public func run(_ spec: ProcessSpec, timeout: Duration? = .seconds(120)) async throws -> ProcessResult {
        let collector = Collector()
        let process = try spawn(spec) { stream, data in collector.append(stream, data) }
        let timer = timeout.map { limit in
            Task.detached {
                try await Task.sleep(for: limit)
                collector.markTimedOut()
                process.terminate(grace: .seconds(2))
            }
        }
        let status = await withTaskCancellationHandler {
            await process.wait()
        } onCancel: {
            process.terminate(grace: .seconds(2))
        }
        timer?.cancel()
        try Task.checkCancellation()
        return collector.result(status: status)
    }

    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var output = Data()
        private var error = Data()
        private var timedOut = false

        func append(_ stream: SpawnedProcess.Stream, _ data: Data) {
            lock.withLock {
                if stream == .output { output.append(data) } else { error.append(data) }
            }
        }

        func markTimedOut() {
            lock.withLock { timedOut = true }
        }

        func result(status: Int32) -> ProcessResult {
            lock.withLock {
                ProcessResult(status: status, standardOutput: output, standardError: error, timedOut: timedOut)
            }
        }
    }
}
