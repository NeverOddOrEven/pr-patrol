import Foundation

/// `meta.json`.
public struct RunMeta: Codable, Equatable, Sendable {
    public var runId: String
    public var repository: String
    public var number: Int
    public var agent: AgentKind
    public var binaryPath: String
    public var binaryVersion: String
    public var mode: SessionMode
    public var modelRequested: String?
    public var modelReported: String?
    public var effort: String
    public var context: String
    public var postMode: PostMode
    public var harnessId: String
    public var harnessSha256: String
    public var contractVersion: Int
    public var headSha: String
    public var baseSha: String
    public var mergeBase: String
    public var sessionId: String?
    public var startedAt: Date
    public var endedAt: Date?
    public var exitCode: Int32?
}

/// The permanent copy of a run under `runs/` (SPEC §3).
public struct RunArtifacts: Sendable {
    public static let findingsPath = "\(WorktreeManager.scratch)/findings.json"
    public static let briefPath = "\(WorktreeManager.scratch)/brief.json"
    static let promptPath = "\(WorktreeManager.scratch)/prompt.md"

    public let directory: URL

    public init(_ directory: URL) {
        self.directory = directory
    }

    public var transcript: URL { directory.appending(path: "transcript.log") }
    public var stream: URL { directory.appending(path: "agent.jsonl") }
    public var errorOutput: URL { directory.appending(path: "stderr.log") }

    private static let fileLimit = 10_000_000
    /// For the context PR Patrol writes itself, where a diff can be large.
    static let contextLimit = 100_000_000

    /// Copies the contents of the worktree's `.prpatrol/`, redacted.
    ///
    /// The prompt and context are copied only before the agent starts, since posting relies on them.
    /// Anything else the agent leaves goes under `agent-files/`, where it can't stand in for a record.
    public func capture(worktree: URL, redactor: Redactor, beforeLaunch: Bool = false) throws {
        let source = SafeDirectory(worktree)
        let destination = SafeDirectory(directory)
        // Copied by name: the listing below stops at a limit, which the agent's own files can use up.
        for name in ["findings.json", "brief.json"] {
            if let data = try? source.read("\(WorktreeManager.scratch)/\(name)", limit: Self.fileLimit) {
                try destination.write(redactor.redact(data), to: name, permissions: 0o600)
            }
        }
        for path in try source.files(under: WorktreeManager.scratch) {
            let name = String(path.dropFirst(WorktreeManager.scratch.count + 1))
            if name == "findings.json" || name == "brief.json" { continue }
            let isOurs = name == "prompt.md" || name.hasPrefix("context/")
            if isOurs, !beforeLaunch { continue }
            let data: Data
            if isOurs {
                guard let read = try source.read(path, limit: Self.contextLimit) else { continue }
                data = read
            } else {
                // A file too large to be worth keeping is left behind rather than failing the copy.
                guard let read = try? source.read(path, limit: Self.fileLimit) else { continue }
                data = read
            }
            let target = isOurs ? name : "agent-files/\(name)"
            try destination.write(redactor.redact(data), to: target, permissions: 0o600)
        }
    }

    /// Puts a run's prompt, context, findings and brief back into a worktree.
    public func restore(into worktree: URL) throws {
        let source = SafeDirectory(directory)
        let destination = SafeDirectory(worktree)
        try destination.remove(WorktreeManager.scratch)
        for path in ["prompt.md", "findings.json", "brief.json"] + (try source.files(under: "context")) {
            guard let data = try source.read(path, limit: Self.contextLimit) else { continue }
            try destination.write(data, to: "\(WorktreeManager.scratch)/\(path)")
        }
    }

    public func write<Value: Encodable>(_ value: Value, to name: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try SafeDirectory(directory).write(try encoder.encode(value), to: name, permissions: 0o600)
    }

    /// Like `write`, for what describes the agent's setup: nothing in it may carry a secret out.
    public func write<Value: Encodable>(_ value: Value, to name: String, redactor: Redactor) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try SafeDirectory(directory).write(redactor.redact(try encoder.encode(value)), to: name, permissions: 0o600)
    }

    public var instructions: InstructionsRecord? { try? read(InstructionsRecord.self, from: "instructions.json") }
    public var launch: LaunchRecord? { try? read(LaunchRecord.self, from: "launch.json") }

    public func read<Value: Decodable>(_ type: Value.Type, from name: String) throws -> Value? {
        guard let data = try SafeDirectory(directory).read(name, limit: Self.fileLimit) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }

    public var meta: RunMeta? { try? read(RunMeta.self, from: "meta.json") }

    /// Where a sandboxed run's commands put temporary files, as their `TMPDIR`. It is under the run's folder, not `/tmp`,
    /// so that nothing else shares it, and it goes when the run ends.
    public var sandboxTemp: URL { directory.appending(path: "scratch") }

    /// Makes `sandboxTemp` and returns its real path: no `/var` or `/tmp` symlink in it, since sandbox rules match the
    /// real path of what a command opens.
    public func makeSandboxTemp() throws -> String {
        try FileManager.default.createDirectory(at: sandboxTemp, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return sandboxTemp.resolvingSymlinksInPath().path
    }

    public func removeSandboxTemp() {
        try? FileManager.default.removeItem(at: sandboxTemp)
    }

    public var findingsData: Data? { try? SafeDirectory(directory).read("findings.json", limit: FindingsDocument.sizeLimit) }
    public var briefData: Data? { try? SafeDirectory(directory).read("brief.json", limit: BriefDocument.sizeLimit) }
    /// The diff the run's agent was given, which its brief's lines refer to.
    public var diff: UnifiedDiff? {
        (try? SafeDirectory(directory).read("context/diff.patch", limit: Self.fileLimit))?.map(UnifiedDiff.parse)
    }
}

/// Appends session output to a file, redacting as it goes.
public final class TranscriptWriter: @unchecked Sendable {
    // Guards `incoming` and `draining`. Everything else is touched only on `queue`.
    private let lock = NSLock()
    private var incoming = Data()
    private var draining = false
    /// Redacting takes several passes over what is held, which mustn't happen on the thread that hands output over:
    /// for a terminal, the main thread. Chunks that arrive while one drain waits are redacted together.
    private let queue = DispatchQueue(label: "PRPatrol.TranscriptWriter", qos: .utility)
    private var handle: FileHandle?
    private var held = Data()
    private let redactor: Redactor
    /// Held back so that a token split between two chunks is still seen whole.
    private static let overlap = 512
    /// Output with no break in it for this long is written regardless.
    private static let longestWord = 64 * 1024

    public init(_ file: URL, redactor: Redactor) throws {
        let files = FileManager.default
        if !files.fileExists(atPath: file.path) {
            files.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        handle = try FileHandle(forWritingTo: file)
        try handle?.seekToEnd()
        self.redactor = redactor
    }

    public func append(_ data: Data) {
        let schedule = lock.withLock {
            incoming.append(data)
            defer { draining = true }
            return !draining
        }
        if schedule { queue.async { self.drain() } }
    }

    /// On `queue`.
    private func drain() {
        let data = lock.withLock {
            draining = false
            defer { incoming = Data() }
            return incoming
        }
        guard handle != nil, !data.isEmpty else { return }
        held.append(data)
        guard held.count > Self.overlap, let end = cut() else { return }
        try? handle?.write(contentsOf: redactor.redact(Data(held[...end])))
        held = Data(held[held.index(after: end)...])
    }

    /// The last byte to write now: a line end, or failing that a space or control character, so
    /// that nothing is judged by half. A token cut in two matches no pattern in either part.
    private func cut() -> Data.Index? {
        let whole = redactor.redact(held)
        var ready = held.prefix(held.count - Self.overlap)
        while let end = ready.lastIndex(of: 0x0a) ?? ready.lastIndex(where: { $0 <= 0x20 }) {
            // A header's value follows its name after a space, so a break can fall inside a match.
            if redactor.redact(Data(held[...end])) + redactor.redact(Data(held[held.index(after: end)...])) == whole {
                return end
            }
            ready = held[..<end]
        }
        return held.count > Self.longestWord ? held.index(held.endIndex, offsetBy: -Self.overlap - 1) : nil
    }

    /// Writes what is still held and closes the file, after everything appended before it.
    public func close() {
        queue.sync {
            drain()
            try? handle?.write(contentsOf: redactor.redact(held))
            try? handle?.close()
            handle = nil
            held = Data()
        }
    }
}

/// Watches a worktree's `findings.json`, or another file the agent writes, and reports each new version of it.
public actor FindingsMonitor {
    private let worktree: URL
    private let path: String
    private let limit: Int
    private let onChange: @Sendable (Result<Data, any Error>) async -> Void
    private var last: Data?
    private var watcher: FileWatcher?
    private var timer: Task<Void, Never>?

    public init(
        worktree: URL, path: String = RunArtifacts.findingsPath, limit: Int = FindingsDocument.sizeLimit,
        onChange: @escaping @Sendable (Result<Data, any Error>) async -> Void
    ) {
        self.worktree = worktree
        self.path = path
        self.limit = limit
        self.onChange = onChange
    }

    public func start(interval: Duration = .seconds(3)) {
        let watcher = FileWatcher(file: worktree.appending(path: path)) { [weak self] in
            Task { await self?.check() }
        }
        watcher.start()
        self.watcher = watcher
        // A backstop for the case where the folder itself was replaced, which the watcher misses.
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                await self?.check()
            }
        }
    }

    /// Treats what is there now as already reported.
    public func prime() {
        last = try? SafeDirectory(worktree).read(path, limit: limit)
    }

    public func check() async {
        do {
            guard let data = try SafeDirectory(worktree).read(path, limit: limit),
                  data != last
            else { return }
            last = data
            await onChange(.success(data))
        } catch {
            let marker = Data(error.localizedDescription.utf8)
            guard marker != last else { return }
            last = marker
            await onChange(.failure(error))
        }
    }

    public func stop() {
        watcher?.stop()
        watcher = nil
        timer?.cancel()
        timer = nil
    }
}
