import CryptoKit
import Foundation

/// The refs and commits of a PR once fetched.
public struct FetchedPR: Equatable, Sendable {
    public var headSha: String
    public var baseSha: String
    public var mergeBase: String
}

/// A file too long to search for quoted code.
struct FileTooLarge: Error {}

/// One full bare clone per repository, shared by its worktrees.
public actor MirrorManager {
    let paths: AppPaths
    let git: GitRunner
    private let tokens: any TokenProviding
    private let cloneURL: @Sendable (RepoRef) -> String
    private let lock = KeyedLock()
    private static let partialPrefix = ".cloning-"
    /// The names of the partial clones in progress.
    private var cloning: Set<String> = []

    public init(
        paths: AppPaths,
        git: GitRunner,
        tokens: any TokenProviding,
        cloneURL: @escaping @Sendable (RepoRef) -> String = { GitHubEndpoints(host: $0.host).cloneURL(for: $0) }
    ) {
        self.paths = paths
        self.git = git
        self.tokens = tokens
        self.cloneURL = cloneURL
    }

    /// Serializes work on one repository.
    func exclusively<Value: Sendable>(_ repo: RepoRef, _ body: @escaping @Sendable () async throws -> Value) async throws -> Value {
        try await lock.run(repo.key, body)
    }

    private static let excluded = [
        ".prpatrol", ".prpatrol/", "CLAUDE.md", "AGENTS.md", "AGENT.md", "GEMINI.md", ".cursorrules", ".cursor/", ".claude/",
        ".grok/", ".github/copilot-instructions.md", ".github/instructions/",
    ]

    /// Agents have write access to the mirror, so its configuration is rewritten from this
    /// template before git is used on it: a planted filter or proxy would otherwise take effect.
    /// Sparse checkout applies only to worktrees given patterns (fix worktrees). Files there outside the patterns are
    /// put in place by the sanitizer, and git is told to expect them rather than show them as changes.
    func restoreConfiguration(of repo: RepoRef) throws {
        let mirror = SafeDirectory(paths.mirror(for: repo))
        let config = """
        [core]
        \trepositoryformatversion = 0
        \tfilemode = true
        \tbare = true
        \tignorecase = true
        \tprecomposeunicode = true
        \tlogallrefupdates = false
        \thooksPath = /dev/null
        \tfsmonitor = false
        \tsparseCheckout = true
        \tsparseCheckoutCone = false
        [sparse]
        \texpectFilesOutsideOfPatterns = true
        [remote "origin"]
        \turl = \(cloneURL(repo))

        """
        try mirror.write(Data(config.utf8), to: "config")
        try mirror.write(Data((Self.excluded.joined(separator: "\n") + "\n").utf8), to: "info/exclude")
        try mirror.remove("info/attributes")
    }

    /// Clones on first use. The caller holds the repository's lock.
    func ensure(_ repo: RepoRef, host: GitHubHost) async throws -> URL {
        let mirror = paths.mirror(for: repo)
        let files = FileManager.default
        if files.fileExists(atPath: mirror.appending(path: "HEAD").path) {
            try restoreConfiguration(of: repo)
            return mirror
        }
        try files.createDirectory(at: mirror.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Cloned beside the destination and renamed, so an interrupted clone isn't mistaken for a mirror.
        let partial = mirror.deletingLastPathComponent().appending(path: "\(Self.partialPrefix)\(UUID().uuidString)")
        cloning.insert(partial.lastPathComponent)
        defer {
            try? files.removeItem(at: partial)
            cloning.remove(partial.lastPathComponent)
        }
        _ = try await git.run(
            ["clone", "--bare", "--quiet", "--", cloneURL(repo), partial.path],
            credential: try await credential(for: host), timeout: .seconds(3600)
        )
        try? files.removeItem(at: mirror)
        try files.moveItem(at: partial, to: mirror)
        try restoreConfiguration(of: repo)
        return mirror
    }

    /// Deletes what clones cut short by a quit or crash left behind, which their own cleanup never got to.
    /// - Returns: The folders deleted.
    @discardableResult
    public func removeAbandonedClones() -> [URL] {
        let files = FileManager.default
        var removed: [URL] = []
        // Owner folders are directly under `mirrors/`, or one level down for hosts other than github.com.
        func visit(_ directory: URL, depth: Int) {
            let entries = (try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
            for entry in entries where (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let name = entry.lastPathComponent
                if name.hasPrefix(Self.partialPrefix) {
                    guard depth > 0, !cloning.contains(name), AppPaths.isContained(entry, in: paths.mirrors),
                          (try? files.removeItem(at: entry)) != nil
                    else { continue }
                    removed.append(entry)
                } else if depth < 2, !name.hasSuffix(".git") {
                    visit(entry, depth: depth + 1)
                }
            }
        }
        visit(paths.mirrors, depth: 0)
        return removed
    }

    private func credential(for host: GitHubHost) async throws -> GitCredential {
        GitCredential(host: host.host, token: try await tokens.token(for: host))
    }

    /// Fetches a PR's head (which works for forks) and its base branch. The caller holds the lock.
    func fetch(_ pr: PRRef, host: GitHubHost, baseRef: String) async throws -> FetchedPR {
        let mirror = try await ensure(pr.repo, host: host)
        let headRef = "refs/prpatrol/pr/\(pr.number)"
        let baseTarget = "refs/prpatrol/base/\(pr.number)"
        _ = try await git.run(
            ["--git-dir", mirror.path, "fetch", "--quiet", "--no-tags", "--no-recurse-submodules", "--",
             cloneURL(pr.repo), "+refs/pull/\(pr.number)/head:\(headRef)", "+refs/heads/\(baseRef):\(baseTarget)"],
            credential: try await credential(for: host)
        )
        let head = try await git.text(["--git-dir", mirror.path, "rev-parse", "--verify", "\(headRef)^{commit}"])
        let base = try await git.text(["--git-dir", mirror.path, "rev-parse", "--verify", "\(baseTarget)^{commit}"])
        let mergeBase = try await git.text(["--git-dir", mirror.path, "merge-base", base, head])
        return FetchedPR(headSha: head, baseSha: base, mergeBase: mergeBase)
    }

    /// Removes the refs kept for a PR. The caller holds the lock.
    func deleteRefs(for pr: PRRef) async throws {
        let mirror = paths.mirror(for: pr.repo)
        for ref in ["refs/prpatrol/pr/\(pr.number)", "refs/prpatrol/base/\(pr.number)", Self.reviewedRef(pr.number)] {
            _ = try await git.run(["--git-dir", mirror.path, "update-ref", "-d", ref])
        }
        let split = try await git.text(["--git-dir", mirror.path, "for-each-ref", "--format=%(refname)", Self.splitRef(pr.number, "")])
        for ref in split.split(separator: "\n") {
            _ = try await git.run(["--git-dir", mirror.path, "update-ref", "-d", String(ref)])
        }
    }

    static func reviewedRef(_ number: Int) -> String { "refs/prpatrol/reviewed/\(number)" }

    /// Keeps the commit a review covered reachable, so a force-push can't make it vanish.
    public func pinReviewed(_ pr: PRRef, sha: String) async throws {
        guard sha.wholeMatch(of: /[0-9a-f]{40,64}/) != nil else { throw GitFailure(message: "\(sha) isn't a commit id.") }
        try await exclusively(pr.repo) { [self] in
            let mirror = paths.mirror(for: pr.repo)
            guard FileManager.default.fileExists(atPath: mirror.path) else { return }
            try await restoreConfiguration(of: pr.repo)
            let commit = try await git.text(["--git-dir", mirror.path, "rev-parse", "--verify", "\(sha)^{commit}"])
            _ = try await git.run(["--git-dir", mirror.path, "update-ref", Self.reviewedRef(pr.number), commit])
        }
    }

    /// The files that differ between two commits in the mirror, or nil if either is no longer there.
    public func changedFiles(in repo: RepoRef, from old: String, to new: String) async throws -> ChangedFiles? {
        for sha in [old, new] where sha.wholeMatch(of: /[0-9a-f]{40,64}/) == nil {
            throw GitFailure(message: "\(sha) isn't a commit id.")
        }
        return try await exclusively(repo) { [self] in
            let mirror = paths.mirror(for: repo)
            guard FileManager.default.fileExists(atPath: mirror.path) else { return nil }
            try await restoreConfiguration(of: repo)
            for sha in [old, new] {
                guard (try? await git.text(["--git-dir", mirror.path, "rev-parse", "--verify", "\(sha)^{commit}"])) != nil else { return nil }
            }
            let raw = try await git.run([
                "--git-dir", mirror.path, "diff", "--no-ext-diff", "--no-textconv", "--no-color", "--name-status", "-z", old, new, "--",
            ])
            return ChangedFiles.parse(raw)
        }
    }

    /// The fingerprint of a change already in the mirror.
    public func fingerprint(of repo: RepoRef, from base: String, to head: String) async throws -> String {
        try await exclusively(repo) { [self] in
            try await restoreConfiguration(of: repo)
            return try await DiffFingerprint.compute(git: git, gitDirectory: paths.mirror(for: repo), from: base, to: head)
        }
    }

    /// Fetches a PR afresh, to see where it stands.
    public func update(_ pr: PRRef, host: GitHubHost, baseRef: String) async throws -> FetchedPR {
        try await exclusively(pr.repo) { [self] in
            try await fetch(pr, host: host, baseRef: baseRef)
        }
    }

    /// Whether `commit` (a full or abbreviated id) is in the history of `head`, which is to say pushed to the pull request.
    /// False for one the mirror doesn't have, or an abbreviation that names more than one.
    public func contains(_ commit: String, in head: String, repo: RepoRef) async -> Bool {
        guard commit.wholeMatch(of: /[0-9a-fA-F]{7,64}/) != nil, head.wholeMatch(of: /[0-9a-f]{40,64}/) != nil else { return false }
        do {
            return try await exclusively(repo) { [self] in
                try await restoreConfiguration(of: repo)
                _ = try await git.run(["--git-dir", paths.mirror(for: repo).path, "merge-base", "--is-ancestor", commit, head])
                return true
            }
        } catch {
            return false
        }
    }

    static let lineLimit = 10_000_000

    /// The lines of a file at a commit, or nil if there is no such file there.
    public func lines(of path: String, at revision: String, in repo: RepoRef) async throws -> [String]? {
        guard revision.wholeMatch(of: /[0-9a-f]{40,64}/) != nil else {
            throw GitFailure(message: "\(revision) isn't a commit id.")
        }
        return try await exclusively(repo) { [self] in
            try await restoreConfiguration(of: repo)
            let mirror = paths.mirror(for: repo)
            // Asked first, so that a failure to read isn't taken for a missing file, and with the
            // size, so that a file too large is refused before any of it is read.
            let entry = try await git.run(
                ["--git-dir", mirror.path, "--literal-pathspecs", "ls-tree", "-l", "-z", revision, "--", path]
            )
            guard let header = String(decoding: entry, as: UTF8.self).split(separator: "\t").first else { return nil }
            let fields = header.split(separator: " ")
            guard fields.count == 4, fields[1] == "blob" else { return nil }
            if let size = Int(fields[3]), size > Self.lineLimit { throw FileTooLarge() }
            let data = try await git.run(["--git-dir", mirror.path, "cat-file", "blob", "\(revision):\(path)"])
            guard data.count <= Self.lineLimit else { throw FileTooLarge() }
            var lines = data.split(separator: 0x0a, omittingEmptySubsequences: false)
                .map { String(decoding: $0, as: UTF8.self) }
            if lines.last?.isEmpty == true { lines.removeLast() }
            return lines
        }
    }

    /// PR numbers that still have refs in the mirror.
    public func referencedPRs(in repo: RepoRef) async throws -> Set<Int> {
        let mirror = paths.mirror(for: repo)
        guard FileManager.default.fileExists(atPath: mirror.path) else { return [] }
        try restoreConfiguration(of: repo)
        let output = try await git.text(["--git-dir", mirror.path, "for-each-ref", "--format=%(refname)", "refs/prpatrol"])
        return Set(output.split(separator: "\n").compactMap { $0.split(separator: "/").last.flatMap { Int($0) } })
    }
}

// MARK: Split into Stack

extension MirrorManager {
    /// Under the pull request's number, so the last part of the name is never taken for another's.
    static func splitRef(_ number: Int, _ name: String) -> String { "refs/prpatrol/split/\(number)/\(name)" }

    /// `git ls-remote` output as heads by branch, for the branches asked about only.
    private static func heads(_ output: Data, among branches: Set<String>) -> [String: String] {
        var heads: [String: String] = [:]
        for line in String(decoding: output, as: UTF8.self).split(separator: "\n") {
            let fields = line.split(separator: "\t", maxSplits: 1).map(String.init)
            guard fields.count == 2, fields[0].wholeMatch(of: /[0-9a-f]{40,64}/) != nil, fields[1].hasPrefix("refs/heads/") else { continue }
            let name = String(fields[1].dropFirst("refs/heads/".count))
            if branches.contains(name) { heads[name] = fields[0] }
        }
        return heads
    }

    /// The new branches a split of `original` would make that are on GitHub now, with their heads.
    public func splitBranches(_ pr: PRRef, host: GitHubHost, original: String) async throws -> [String: String] {
        try await exclusively(pr.repo) { [self] in
            let mirror = try await ensure(pr.repo, host: host)
            let output = try await git.run(
                ["--git-dir", mirror.path, "ls-remote", "--refs", "--", cloneURL(pr.repo), SplitSession.pattern(original)],
                credential: try await credential(for: host)
            )
            return SplitSession.parts(original, in: String(decoding: output, as: UTF8.self))
                .filter { $0.value.wholeMatch(of: /[0-9a-f]{40,64}/) != nil }
        }
    }

    /// Keeps the head a split starts from, for checking what the split made against it.
    func pinSplitStart(_ pr: PRRef, sha: String) async throws {
        guard sha.wholeMatch(of: /[0-9a-f]{40,64}/) != nil else { throw GitFailure(message: "\(sha) isn't a commit id.") }
        try await exclusively(pr.repo) { [self] in
            try await restoreConfiguration(of: pr.repo)
            _ = try await git.run(["--git-dir", paths.mirror(for: pr.repo).path, "update-ref", Self.splitRef(pr.number, "start"), sha])
        }
    }

    /// Where the pull request's last split started.
    func splitStart(_ pr: PRRef) async throws -> String {
        try await exclusively(pr.repo) { [self] in
            try await restoreConfiguration(of: pr.repo)
            return try await git.text([
                "--git-dir", paths.mirror(for: pr.repo).path, "rev-parse", "--verify", "\(Self.splitRef(pr.number, "start"))^{commit}",
            ])
        }
    }

    /// Fetches a split's branches as GitHub has them, and checks that each part is built on the one below and that the
    /// top part's tree is `start`'s.
    /// - Parameter branches: From the bottom up.
    func checkSplit(_ pr: PRRef, host: GitHubHost, branches: [String], start: String) async throws -> SplitGitCheck {
        try await exclusively(pr.repo) { [self] in
            let mirror = try await ensure(pr.repo, host: host)
            let credential = try await credential(for: host)
            let listed = try await git.run(
                ["--git-dir", mirror.path, "ls-remote", "--refs", "--", cloneURL(pr.repo)] + branches.map { "refs/heads/\($0)" },
                credential: credential
            )
            var check = SplitGitCheck(heads: Self.heads(listed, among: Set(branches)))
            let present = branches.enumerated().filter { check.heads[$0.element] != nil }
            guard !present.isEmpty else { return check }
            _ = try await git.run(
                ["--git-dir", mirror.path, "fetch", "--quiet", "--no-tags", "--no-recurse-submodules", "--", cloneURL(pr.repo)]
                    + present.map { "+refs/heads/\($0.element):\(Self.splitRef(pr.number, "part-\($0.offset + 1)"))" },
                credential: credential
            )
            for (index, branch) in branches.enumerated().dropFirst() {
                guard let below = check.heads[branches[index - 1]], let head = check.heads[branch] else { continue }
                let (status, _) = try await git.answer(
                    ["--git-dir", mirror.path, "merge-base", "--is-ancestor", below, head], answers: [0, 1]
                )
                if status == 1 { check.notOnBelow.append(branch) }
            }
            guard let top = branches.last.flatMap({ check.heads[$0] }) else { return check }
            guard let startTree = try? await git.text(["--git-dir", mirror.path, "rev-parse", "--verify", "\(start)^{tree}"]) else {
                check.uncompared = "the original head, \(shortSHA(start)), is no longer in PR Patrol's copy of the repository."
                return check
            }
            let topTree = try await git.text(["--git-dir", mirror.path, "rev-parse", "--verify", "\(top)^{tree}"])
            if startTree != topTree {
                let stat = try await git.text([
                    "--git-dir", mirror.path, "diff", "--no-ext-diff", "--no-textconv", "--no-color", "--stat=100", start, top, "--",
                ])
                let lines = stat.split(separator: "\n", omittingEmptySubsequences: false)
                check.treeDifference = lines.count > 25
                    ? (lines.prefix(24) + ["… and \(lines.count - 24) more lines"]).joined(separator: "\n")
                    : stat
            }
            return check
        }
    }
}

extension MirrorManager {
    /// The caller holds the repository's lock.
    func analysis(
        _ pr: PRRef, baseSha: String, headSha: String, excluding exclusions: AgentConfigSanitizer.Exclusions = .none
    ) async throws -> InstructionAnalysis {
        try restoreConfiguration(of: pr.repo)
        let mirror = paths.mirror(for: pr.repo)
        let mergeBase = try await git.text(["--git-dir", mirror.path, "merge-base", baseSha, headSha])
        return try await InstructionAnalysis.analyze(
            git: git, gitDirectory: mirror, headSha: headSha, baseSha: baseSha, mergeBase: mergeBase, excluding: exclusions
        )
    }
}

extension MirrorManager: ChangeFingerprinting {
    public func fingerprint(for pr: PRRef, host: GitHubHost, baseRef: String, headSha: String) async throws -> String {
        try await change(for: pr, host: host, baseRef: baseRef, headSha: headSha).fingerprint
    }

    public func change(for pr: PRRef, host: GitHubHost, baseRef: String, headSha: String) async throws -> ChangeFingerprint {
        try await exclusively(pr.repo) { [self] in
            let fetched = try await fetch(pr, host: host, baseRef: baseRef)
            let mirror = paths.mirror(for: pr.repo)
            let mergeBase = fetched.headSha == headSha
                ? fetched.mergeBase
                : try await git.text(["--git-dir", mirror.path, "merge-base", fetched.baseSha, headSha])
            return try await DiffFingerprint.change(git: git, gitDirectory: mirror, from: mergeBase, to: headSha)
        }
    }
}

/// What a PR changes, in a form that tells whether it changed (`fingerprint`) and roughly how much (`summary`).
public struct ChangeFingerprint: Equatable, Sendable {
    public var fingerprint: String
    public var summary: DiffSummary?

    public init(fingerprint: String, summary: DiffSummary? = nil) {
        self.fingerprint = fingerprint
        self.summary = summary
    }
}

/// The size of a change and the files in it that deserve a second look. Stored with the PR.
public struct DiffSummary: Codable, Equatable, Sendable {
    public var files = 0
    public var additions = 0
    public var deletions = 0
    public var binaryFiles = 0
    /// Files that configure an agent CLI (instructions, hooks, servers, skills), capped.
    public var agentConfig: [String] = []
    /// Files that define builds and pipelines, capped.
    public var ci: [String] = []

    public static let listLimit = 20

    public init() {}

    public var touchesConfiguration: Bool { !agentConfig.isEmpty || !ci.isEmpty }

    /// Paths of pipelines, which a PR can use to run code with the repository's credentials.
    static func isPipeline(_ path: String) -> Bool {
        let folded = path.folding(options: .caseInsensitive, locale: nil).precomposedStringWithCanonicalMapping
        let parts = folded.split(separator: "/").map(String.init)
        if let index = parts.firstIndex(of: ".github"), parts.count > index + 1, parts[index + 1] == "workflows" { return true }
        if parts.contains(".circleci") || parts.contains(".buildkite") { return true }
        return ["jenkinsfile", ".gitlab-ci.yml", "azure-pipelines.yml", "bitrise.yml"].contains(parts.last ?? "")
    }
}

/// Identifies what a PR changes, independent of the commits that carry it (SPEC §5).
public enum DiffFingerprint {
    static let options = ["--no-ext-diff", "--no-textconv", "--no-color", "--find-renames", "--diff-algorithm=myers"]

    public static func compute(git: GitRunner, gitDirectory: URL, from base: String, to head: String) async throws -> String {
        try await change(git: git, gitDirectory: gitDirectory, from: base, to: head).fingerprint
    }

    public static func change(git: GitRunner, gitDirectory: URL, from base: String, to head: String) async throws -> ChangeFingerprint {
        func diff(_ extra: [String]) async throws -> Data {
            try await git.run(["--git-dir", gitDirectory.path, "diff"] + options + extra + [base, head, "--"])
        }
        let patch = try await diff(["-U0"])
        let identity = try await git.run(["--git-dir", gitDirectory.path, "patch-id", "--verbatim"], input: patch)
        let patchID = String(decoding: identity, as: UTF8.self).split(separator: " ").first.map(String.init) ?? ""
        let raw = String(decoding: try await diff(["--raw", "--no-abbrev", "-z"]), as: UTF8.self)
        let numbers = String(decoding: try await diff(["--numstat", "-z"]), as: UTF8.self)
        let summary = summarize(raw: raw, binary: binaryPaths(numbers))
        let digest = SHA256.hash(data: Data("\(patchID)\n\(summary)".utf8))
        return ChangeFingerprint(
            fingerprint: digest.map { String(format: "%02x", $0) }.joined(),
            summary: summarizeChange(raw: raw, numstat: numbers)
        )
    }

    /// File and line counts, and which files configure an agent or a pipeline.
    static func summarizeChange(raw: String, numstat: String) -> DiffSummary {
        var summary = DiffSummary()
        var fields = raw.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)[...]
        var agent: [String] = []
        var pipelines: [String] = []
        while let header = fields.popFirst() {
            let parts = header.dropFirst().split(separator: " ").map(String.init)
            guard header.hasPrefix(":"), parts.count == 5 else { continue }
            let status = String(parts[4].prefix(1))
            var paths: [String] = []
            for _ in 0..<(status == "R" || status == "C" ? 2 : 1) {
                if let path = fields.popFirst() { paths.append(path) }
            }
            summary.files += 1
            let symlink = parts[1] == "120000" || parts[0] == "120000"
            for path in paths {
                if AgentConfigSanitizer.classify(path, isSymlink: symlink) != nil, !agent.contains(path) { agent.append(path) }
                if DiffSummary.isPipeline(path), !pipelines.contains(path) { pipelines.append(path) }
            }
        }
        summary.agentConfig = Array(agent.sorted().prefix(DiffSummary.listLimit))
        summary.ci = Array(pipelines.sorted().prefix(DiffSummary.listLimit))
        var counts = numstat.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)[...]
        while let entry = counts.popFirst() {
            let parts = entry.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else { continue }
            if parts[2].isEmpty {
                _ = counts.popFirst()
                _ = counts.popFirst()
            }
            if parts[0] == "-" {
                summary.binaryFiles += 1
            } else {
                summary.additions += Int(parts[0]) ?? 0
                summary.deletions += Int(parts[1]) ?? 0
            }
        }
        return summary
    }

    /// Modes, status, and paths per file. Blob IDs are left out because they change when the base
    /// does, except for binary files, whose content the patch ID doesn't see.
    static func summarize(raw: String, binary: Set<String>) -> String {
        var fields = raw.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)[...]
        var lines: [String] = []
        while let header = fields.popFirst() {
            let parts = header.dropFirst().split(separator: " ").map(String.init)
            guard header.hasPrefix(":"), parts.count == 5 else { continue }
            let status = String(parts[4].prefix(1))
            var paths: [String] = []
            for _ in 0..<(status == "R" || status == "C" ? 2 : 1) {
                if let path = fields.popFirst() { paths.append(path) }
            }
            let content = paths.last.map(binary.contains) == true ? parts[3] : ""
            lines.append(([parts[0], parts[1], status, content] + paths).joined(separator: "\t"))
        }
        return lines.joined(separator: "\n")
    }

    static func binaryPaths(_ numstat: String) -> Set<String> {
        var fields = numstat.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)[...]
        var binary: Set<String> = []
        while let entry = fields.popFirst() {
            let parts = entry.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else { continue }
            var path = parts[2]
            // A rename leaves the path empty and puts the old and new names in the next two fields.
            if path.isEmpty {
                _ = fields.popFirst()
                path = fields.popFirst() ?? ""
            }
            if parts[0] == "-", parts[1] == "-" { binary.insert(path) }
        }
        return binary
    }
}


/// The files that differ between two commits.
public struct ChangedFiles: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        /// `A`dded, `M`odified, `D`eleted, `R`enamed, `C`opied or `T`ype changed.
        public var status: String
        public var path: String
        public var oldPath: String?
    }

    public static let limit = 200

    public var files: [Entry]
    /// Whether there were more than `limit`.
    public var truncated: Bool

    static func parse(_ data: Data) -> ChangedFiles {
        var fields = String(decoding: data, as: UTF8.self).split(separator: "\0", omittingEmptySubsequences: true).map(String.init)[...]
        var files: [Entry] = []
        var truncated = false
        while let status = fields.popFirst() {
            let kind = String(status.prefix(1))
            let renamed = kind == "R" || kind == "C"
            guard let first = fields.popFirst() else { break }
            let second = renamed ? fields.popFirst() : nil
            if files.count >= limit {
                truncated = true
                continue
            }
            files.append(Entry(status: kind, path: second ?? first, oldPath: renamed ? first : nil))
        }
        return ChangedFiles(files: files, truncated: truncated)
    }
}
