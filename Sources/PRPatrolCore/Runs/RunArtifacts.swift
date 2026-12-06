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
    static let promptPath = "\(WorktreeManager.scratch)/prompt.md"

    public let directory: URL

    public init(_ directory: URL) {
        self.directory = directory
    }

    public var transcript: URL { directory.appending(path: "transcript.log") }
    public var stream: URL { directory.appending(path: "agent.jsonl") }
    public var errorOutput: URL { directory.appending(path: "stderr.log") }

    private static let fileLimit = 10_000_000

    /// Copies the contents of the worktree's `.prpatrol/`, redacted.
    public func capture(worktree: URL, redactor: Redactor) throws {
        let source = SafeDirectory(worktree)
        let destination = SafeDirectory(directory)
        for path in try source.files(under: WorktreeManager.scratch) {
            // A file too large to be one of ours is left behind rather than failing the copy.
            guard let data = try? source.read(path, limit: Self.fileLimit) else { continue }
            try destination.write(redactor.redact(data), to: String(path.dropFirst(WorktreeManager.scratch.count + 1)), permissions: 0o600)
        }
    }

    /// Puts a run's prompt, context and findings back into a worktree.
    public func restore(into worktree: URL) throws {
        let source = SafeDirectory(directory)
        let destination = SafeDirectory(worktree)
        try destination.remove(WorktreeManager.scratch)
        for path in ["prompt.md", "findings.json"] + (try source.files(under: "context")) {
            guard let data = try source.read(path, limit: Self.fileLimit) else { continue }
            try destination.write(data, to: "\(WorktreeManager.scratch)/\(path)")
        }
    }

    public func write<Value: Encodable>(_ value: Value, to name: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try SafeDirectory(directory).write(try encoder.encode(value), to: name, permissions: 0o600)
    }

    public func read<Value: Decodable>(_ type: Value.Type, from name: String) throws -> Value? {
        guard let data = try SafeDirectory(directory).read(name, limit: Self.fileLimit) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }

    public var meta: RunMeta? { try? read(RunMeta.self, from: "meta.json") }

    public var findingsData: Data? { try? SafeDirectory(directory).read("findings.json", limit: FindingsDocument.sizeLimit) }
}

/// Appends session output to a file, redacting as it goes.
public final class TranscriptWriter: @unchecked Sendable {
    // Guards every mutable property below.
    private let lock = NSLock()
    private var handle: FileHandle?
    private var held = Data()
    private let redactor: Redactor
    /// Held back so that a token split between two chunks is still seen whole.
    private static let overlap = 512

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
        lock.withLock {
            guard handle != nil else { return }
            held = redactor.redact(held + data)
            guard held.count > Self.overlap else { return }
            try? handle?.write(contentsOf: held.prefix(held.count - Self.overlap))
            held = Data(held.suffix(Self.overlap))
        }
    }

    public func close() {
        lock.withLock {
            try? handle?.write(contentsOf: redactor.redact(held))
            try? handle?.close()
            handle = nil
            held = Data()
        }
    }
}

/// Watches a worktree's `findings.json` and reports each new version of it.
public actor FindingsMonitor {
    private let worktree: URL
    private let onChange: @Sendable (Result<Data, any Error>) async -> Void
    private var last: Data?
    private var watcher: FileWatcher?
    private var timer: Task<Void, Never>?

    public init(worktree: URL, onChange: @escaping @Sendable (Result<Data, any Error>) async -> Void) {
        self.worktree = worktree
        self.onChange = onChange
    }

    public func start(interval: Duration = .seconds(3)) {
        let watcher = FileWatcher(file: worktree.appending(path: RunArtifacts.findingsPath)) { [weak self] in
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
        last = try? SafeDirectory(worktree).read(RunArtifacts.findingsPath, limit: FindingsDocument.sizeLimit)
    }

    public func check() async {
        do {
            guard let data = try SafeDirectory(worktree).read(RunArtifacts.findingsPath, limit: FindingsDocument.sizeLimit),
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
