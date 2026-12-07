import Foundation

/// Stops a PR from configuring the agent that reviews it (SPEC §6). Instruction and rule files
/// come from the base branch; every other kind of repository agent configuration is removed,
/// because hooks, servers, settings, skills, and commands can all run code from the worktree.
public enum AgentConfigSanitizer {
    public enum Kind: Equatable, Sendable {
        case instructions, other
    }

    /// Nil if the path has nothing to do with agent configuration.
    public static func classify(_ path: String, isSymlink: Bool = false) -> Kind? {
        // The default APFS volume ignores normalization and applies full case folding, so that
        // `.curſor` opens `.cursor`. `lowercased()` doesn't fold such characters.
        let parts = path.folding(options: .caseInsensitive, locale: nil).precomposedStringWithCanonicalMapping
            .split(separator: "/").map(String.init)
        for (index, part) in parts.enumerated() {
            let rest = Array(parts[(index + 1)...])
            switch part {
            case ".claude":
                if rest == ["claude.md"] || (rest.first == "rules" && rest.count > 1) { return .instructions }
                return .other
            case ".cursor":
                return rest.first == "rules" && rest.count > 1 ? .instructions : .other
            case ".grok":
                // Grok Build, which the Cursor CLI has become, reads rules from here and config of every other kind.
                return rest.first == "rules" && rest.count > 1 ? .instructions : .other
            case ".copilot", ".agents", ".codex", ".claude-plugin", ".grok-plugin":
                return .other
            case ".github":
                if rest == ["copilot-instructions.md"] || (rest.first == "instructions" && rest.count > 1) {
                    return .instructions
                }
                if let next = rest.first,
                   ["hooks", "agents", "skills", "prompts", "copilot", "chatmodes", "extensions", "mcp.json", "lsp.json"].contains(next) {
                    return .other
                }
                // A linked parent folder could smuggle any of the above in under another name.
                if rest.isEmpty, isSymlink { return .other }
            case ".vscode":
                if rest == ["mcp.json"] || (rest.isEmpty && isSymlink) { return .other }
            default:
                break
            }
        }
        // GitHub's own blog says Copilot reads a language-server file from the repository root as well as
        // from `.github/`. Elsewhere in the tree such a file is ordinary content.
        if parts == ["lsp.json"] { return .other }
        switch parts.last {
        case "claude.md", "agents.md", "agent.md", "gemini.md", ".cursorrules": return .instructions
        case "claude.local.md", ".mcp.json": return .other
        default: return nil
        }
    }

    struct Entry: Equatable {
        var mode: String
        var object: String
        var path: String
        /// Nil for entries that aren't files (submodules).
        var size: Int?
        var isSymlink: Bool { mode == "120000" }
        var isBlob: Bool { mode != "160000" }
    }

    static func tree(_ revision: String, git: GitRunner, gitDirectory: URL) async throws -> [Entry] {
        let output = try await git.run(["--git-dir", gitDirectory.path, "ls-tree", "-r", "-l", "-z", "--full-tree", revision])
        return String(decoding: output, as: UTF8.self).split(separator: "\0").compactMap { line in
            guard let tab = line.firstIndex(of: "\t") else { return nil }
            // The size is padded with spaces, which splitting drops.
            let fields = line[..<tab].split(separator: " ").map(String.init)
            guard fields.count == 4 else { return nil }
            return Entry(
                mode: fields[0], object: fields[2], path: String(line[line.index(after: tab)...]), size: Int(fields[3])
            )
        }
    }

    /// Where a symlink in a tree leads, if it stays inside the tree and ends at a file.
    static func resolve(_ entry: Entry, in entries: [String: Entry], read: (Entry) async throws -> Data) async throws -> Entry? {
        var current = entry
        for _ in 0..<5 {
            guard current.isSymlink else { return current.isBlob ? current : nil }
            let target = String(decoding: try await read(current), as: UTF8.self)
            guard !target.hasPrefix("/") else { return nil }
            var parts = current.path.split(separator: "/").map(String.init).dropLast()
            for part in target.split(separator: "/").map(String.init) {
                if part == ".." {
                    guard parts.popLast() != nil else { return nil }
                } else if part != "." {
                    parts.append(part)
                }
            }
            guard let next = entries[parts.joined(separator: "/")] else { return nil }
            current = next
        }
        return nil
    }

    static let sizeLimit = 2_000_000

    /// Base-branch instruction files to leave out of a worktree. This can only subtract: it is compared with the paths
    /// of the base branch's own files and never decides which version of a file is used, nor what is written where.
    public struct Exclusions: Equatable, Sendable {
        /// Exact paths chosen for one run.
        public var paths: Set<String>
        /// From the repository's settings. A pattern with no `/` matches at any depth. Matching ignores case.
        public var globs: [String]

        public static let none = Exclusions()

        public init(paths: Set<String> = [], globs: [String] = []) {
            self.paths = paths
            self.globs = globs
        }

        public var isEmpty: Bool { paths.isEmpty && globs.isEmpty }

        func reason(for path: String) -> Report.Exclusion? {
            if paths.contains(path) { return .chosen }
            let folded = path.folding(options: .caseInsensitive, locale: nil)
            for glob in globs {
                let pattern = glob.folding(options: .caseInsensitive, locale: nil)
                if PathGlob(pattern.contains("/") ? pattern : "**/" + pattern).matches(folded) { return .repository }
            }
            return nil
        }
    }

    /// What preparing a worktree does about agent configuration, worked out without touching anything.
    public struct Report: Codable, Equatable, Sendable {
        public enum Exclusion: String, Codable, Sendable {
            /// Switched off for this run.
            case chosen
            /// Left out by the repository's `instructionExcludes`.
            case repository
        }

        public enum Skip: String, Codable, Sendable {
            /// Over the size limit, so it isn't read.
            case tooLarge
            /// A link that leaves the repository, loops, or doesn't end at a file.
            case brokenLink
        }

        /// A base-branch instruction file that is put into the worktree, or would be but for `skipped`.
        public struct Inherited: Codable, Equatable, Sendable {
            public var path: String
            /// The content that is used: after following links inside the repository.
            public var blob: String
            public var size: Int?
            public var isLink: Bool
            /// Which agents read a file at this path (from `AgentInstructionFiles`).
            public var readBy: [AgentKind]
            public var skipped: Skip?
            /// Set when the file is on the base branch but was left out, so the agent doesn't get it.
            public var excluded: Exclusion?

            /// Whether the agent gets this file.
            public var isLoaded: Bool { skipped == nil && excluded == nil }
        }

        public var inherited: [Inherited]
        /// Files in the PR's head that were removed from the worktree: configuration of every kind,
        /// and the PR's own copy of each instruction file.
        public var removed: [String]
    }

    struct Plan {
        var report: Report
        /// Base files to write, with where their content comes from.
        var writes: [(path: String, source: Entry)]
        var removals: [String]
        /// Everything the PR has at a path that is removed or replaced, which git should be told to ignore.
        var altered: Set<String>
    }

    /// Decides what `apply` will do, given the two trees. Reads only links, to follow them.
    static func plan(
        head: [Entry], base: [Entry], excluding exclusions: Exclusions = .none, read: (Entry) async throws -> Data
    ) async throws -> Plan {
        let baseByPath = Dictionary(base.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let headPaths = Set(head.map(\.path))
        var altered: Set<String> = []
        var removals: [String] = []
        for entry in head where classify(entry.path, isSymlink: entry.isSymlink) != nil {
            removals.append(entry.path)
            altered.insert(entry.path)
        }

        var inherited: [Report.Inherited] = []
        var writes: [(path: String, source: Entry)] = []
        for entry in base where classify(entry.path, isSymlink: entry.isSymlink) == .instructions && entry.isBlob {
            var item = Report.Inherited(
                path: entry.path, blob: entry.object, size: entry.size, isLink: entry.isSymlink,
                readBy: AgentInstructionFiles.readers(of: entry.path), skipped: nil, excluded: nil
            )
            if let reason = exclusions.reason(for: entry.path) {
                item.excluded = reason
                inherited.append(item)
                continue
            }
            guard let source = try await resolve(entry, in: baseByPath, read: read) else {
                item.skipped = .brokenLink
                inherited.append(item)
                continue
            }
            item.blob = source.object
            item.size = source.size
            if (source.size ?? Int.max) > sizeLimit {
                item.skipped = .tooLarge
                inherited.append(item)
                continue
            }
            inherited.append(item)
            // A PR file standing where a folder is needed gets replaced, so it counts as altered.
            var prefix = ""
            for part in entry.path.split(separator: "/").dropLast() {
                prefix += prefix.isEmpty ? String(part) : "/\(part)"
                if headPaths.contains(prefix) { altered.insert(prefix) }
            }
            if headPaths.contains(entry.path) { altered.insert(entry.path) }
            writes.append((entry.path, source))
        }
        return Plan(
            report: Report(inherited: inherited, removed: removals.sorted()),
            writes: writes, removals: removals, altered: altered
        )
    }

    /// What preparing a worktree would do for these two commits, for showing before it happens.
    public static func report(
        git: GitRunner, gitDirectory: URL, headSha: String, baseSha: String, excluding exclusions: Exclusions = .none
    ) async throws -> Report {
        let head = try await tree(headSha, git: git, gitDirectory: gitDirectory)
        let base = try await tree(baseSha, git: git, gitDirectory: gitDirectory)
        return try await plan(head: head, base: base, excluding: exclusions) { entry in
            try await git.run(["--git-dir", gitDirectory.path, "cat-file", "blob", entry.object])
        }.report
    }

    /// How `apply` keeps the PR's configuration out of a worktree.
    public enum Containment: Sendable {
        /// Hides what it removes and replaces from git (skip-worktree). Enough where nothing moves the checkout.
        case hide
        /// Also git's sparse checkout, so that a rebase, reset or checkout on the branch keeps configuration out too,
        /// and doesn't refuse to touch the files put in its place. `patternFile` is the worktree's sparse-checkout
        /// file, relative to `gitDirectory`. `populate` checks out a worktree added with `--no-checkout`.
        case sparse(patternFile: String, populate: Bool)
    }

    @discardableResult
    public static func apply(
        git: GitRunner, gitDirectory: URL, worktree: URL, headSha: String, baseSha: String,
        excluding exclusions: Exclusions = .none, containment: Containment = .hide
    ) async throws -> Report {
        let head = try await tree(headSha, git: git, gitDirectory: gitDirectory)
        let base = try await tree(baseSha, git: git, gitDirectory: gitDirectory)
        func blob(_ entry: Entry) async throws -> Data {
            try await git.run(["--git-dir", gitDirectory.path, "cat-file", "blob", entry.object])
        }
        let plan = try await plan(head: head, base: base, excluding: exclusions, read: blob)
        if case .sparse(let patternFile, let populate) = containment {
            let configuration = (head + base).filter { classify($0.path, isSymlink: $0.isSymlink) != nil }.map(\.path)
            let patterns = try sparsePatterns(exact: configuration + plan.altered)
            try SafeDirectory(gitDirectory).write(Data(patterns.utf8), to: patternFile)
            // A fresh checkout leaves out what the patterns name; `reapply` keeps work in progress as it is.
            let command = populate ? ["read-tree", "-mu", "HEAD"] : ["sparse-checkout", "reapply"]
            _ = try await git.run(command, in: worktree)
        }
        let directory = SafeDirectory(worktree)
        for path in plan.removals { try directory.remove(path) }
        for write in plan.writes {
            try directory.write(try await blob(write.source), to: write.path)
        }

        // Keeps the replacements from showing up as changes in the worktree.
        if !plan.altered.isEmpty {
            let list = Data(plan.altered.sorted().map { $0 + "\0" }.joined().utf8)
            _ = try await git.run(["update-index", "--skip-worktree", "-z", "--stdin"], in: worktree, input: list)
        }
        return plan.report
    }

    /// Every kind of path `classify` knows, at any depth. Patterns match regardless of case, as the mirror sets
    /// `core.ignorecase`.
    static let sparseNames = [
        "CLAUDE.md", "CLAUDE.local.md", "AGENTS.md", "AGENT.md", "GEMINI.md", ".cursorrules", ".mcp.json", "/lsp.json",
        ".claude/", ".cursor/", ".grok/", ".copilot/", ".agents/", ".codex/", ".claude-plugin/", ".grok-plugin/",
        "**/.github/copilot-instructions.md", "**/.github/instructions/", "**/.github/hooks/", "**/.github/agents/",
        "**/.github/skills/", "**/.github/prompts/", "**/.github/copilot/", "**/.github/chatmodes/",
        "**/.github/extensions/", "**/.github/mcp.json", "**/.github/lsp.json", "**/.vscode/mcp.json",
        "/\(WorktreeManager.scratch)/",
    ]

    /// Sparse-checkout patterns (git's non-cone kind, in gitignore syntax) that take everything but agent configuration:
    /// the names `classify` knows, and `exact` spelled out, for the spellings only its folding catches and the paths
    /// `apply` replaces for other reasons.
    static func sparsePatterns(exact: [String]) throws -> String {
        var lines = ["/*"] + sparseNames.map { "!" + $0 }
        for path in Set(exact).sorted() {
            // A pattern is one line, so a path with a line break in it can't be named.
            guard !path.contains(where: \.isNewline) else {
                throw GitFailure(message: "Can't keep \(path.debugDescription) out of the checkout: its name has a line break in it.")
            }
            lines.append("!/" + escapePattern(path))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Escapes what gitignore syntax would read as a wildcard, and trailing spaces, which it would drop.
    static func escapePattern(_ path: String) -> String {
        var escaped = ""
        for character in path {
            if "\\*?[".contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
        var trailing = 0
        while escaped.hasSuffix(" ") {
            escaped.removeLast()
            trailing += 1
        }
        return escaped + String(repeating: "\\ ", count: trailing)
    }
}
