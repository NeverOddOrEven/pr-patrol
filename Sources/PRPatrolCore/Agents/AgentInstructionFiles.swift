import Foundation

/// Which repository files each agent CLI reads as instructions, from `docs/agent-cli-notes.md`
/// (checked 2026-12-06, from documentation; only Claude Code could be tried locally).
///
/// This feeds the review briefing. It does not decide what the sanitizer removes: that keeps the
/// union of every agent, and `AgentInstructionFilesTests` checks the two agree.
public struct AgentInstructionSources: Equatable, Sendable {
    public enum Load: Equatable, Sendable {
        /// Read when the session starts, at the working directory and above.
        case atStart
        /// Read once the agent touches a file in the directory, or one the rule's pattern matches.
        case onDemand
        /// The documentation doesn't say.
        case unstated
    }

    public struct Entry: Equatable, Sendable {
        /// The documented location. `**` stands for any depth of folders, `*` for any name.
        public var pattern: String
        /// A real path of this kind, for checking the table against the sanitizer.
        public var example: String
        public var load: Load
        /// Whether the file carries its own condition on which files it applies to.
        public var pathScoped: Bool
        public var note: String?

        init(_ pattern: String, example: String? = nil, load: Load = .atStart, pathScoped: Bool = false, note: String? = nil) {
            self.pattern = pattern
            self.example = example ?? pattern
            self.load = load
            self.pathScoped = pathScoped
            self.note = note
        }
    }

    public struct Imports: Equatable, Sendable {
        /// What starts an import, such as `@`.
        public var marker: String
        /// Files in which imports are expanded; nil means any instruction file.
        public var inFiles: [String]?
        public var note: String
    }

    public enum ParentWalk: Equatable, Sendable {
        /// Instruction files in every parent folder, up to the root of the filesystem.
        case toFilesystemRoot
        /// Up to the root of the git repository only.
        case toGitRoot
    }

    public var agent: AgentKind
    /// Whether every line here comes from documentation alone.
    public var verifiedLocally: Bool
    public var repository: [Entry]
    public var imports: Imports?
    public var parents: ParentWalk
    /// Instruction files outside the repository that the agent also reads. PR Patrol does not control them.
    public var userLevel: [String]
    /// Names of the files read in each parent folder, when `parents` reaches above the working directory.
    public var parentFiles: [String]
}

public enum AgentInstructionFiles {
    public static func sources(for agent: AgentKind) -> AgentInstructionSources {
        switch agent {
        case .claude: claude
        case .cursor: cursor
        case .copilot: copilot
        case .grok: grok
        }
    }

    public static var all: [AgentInstructionSources] { AgentKind.allCases.map(sources(for:)) }

    /// The agents that read a file at this path, matching the table's patterns at any depth, case-folded.
    public static func readers(of path: String) -> [AgentKind] {
        let folded = path.folding(options: .caseInsensitive, locale: nil).precomposedStringWithCanonicalMapping
        return AgentKind.allCases.filter { agent in
            sources(for: agent).repository.contains { entry in
                PathGlob("**/" + entry.pattern.folding(options: .caseInsensitive, locale: nil)).matches(folded)
            }
        }
    }

    // Claude Code 2.1.337, docs at code.claude.com/docs/en/memory. Imports and loading come from the docs;
    // the CLI itself was checked for `--help` only.
    static let claude = AgentInstructionSources(
        agent: .claude, verifiedLocally: false,
        repository: [
            .init("CLAUDE.md", example: "app/CLAUDE.md", note: "Nested ones load when a file in that folder is touched."),
            .init(".claude/CLAUDE.md"),
            .init("CLAUDE.local.md", example: "CLAUDE.local.md", note: "Meant to be untracked; PR Patrol removes it if a PR adds one."),
            .init(".claude/rules/**/*.md", example: ".claude/rules/a/b.md", note: "Rules without `paths:` load at start."),
            .init(".claude/rules/**/*.md", example: ".claude/rules/a/b.md", load: .onDemand, pathScoped: true,
                  note: "Rules with a `paths:` front-matter list."),
            .init("AGENTS.md", example: "app/AGENTS.md", note: "Only when there is no CLAUDE.md in the folder or above it."),
            .init(".claude/AGENTS.md", note: "Read by Claude Code. PR Patrol removes it with the rest of .claude/, so it never reaches the worktree."),
        ],
        imports: .init(
            marker: "@", inFiles: ["CLAUDE.md", "AGENTS.md"],
            note: "`@path`, relative to the importing file, up to four levels deep. Not read inside code spans or blocks. "
                + "A path outside the repository asks for approval first."
        ),
        parents: .toFilesystemRoot,
        userLevel: ["~/.claude/CLAUDE.md", "~/.claude/rules/", "/Library/Application Support/ClaudeCode/CLAUDE.md"],
        parentFiles: ["CLAUDE.md", "CLAUDE.local.md", "AGENTS.md"]
    )

    // Grok Build's documentation, at docs.grok.com.
    private static let grokRepository: [AgentInstructionSources.Entry] = [
        .init("AGENTS.md", example: "app/AGENTS.md"),
        .init("AGENT.md", example: "AGENT.md"),
        .init("CLAUDE.md", example: "app/CLAUDE.md"),
        .init("CLAUDE.local.md"),
        .init(".claude/CLAUDE.md"),
        .init(".cursor/rules/*.md", example: ".cursor/rules/style.md", note: "Not in sub-folders. `.mdc` is not loaded."),
        .init(".claude/rules/*.md", example: ".claude/rules/style.md", note: "Not in sub-folders."),
        .init(".grok/rules/*.md", example: ".grok/rules/style.md", note: "Not in sub-folders."),
    ]

    static let grok = AgentInstructionSources(
        agent: .grok, verifiedLocally: false,
        repository: grokRepository,
        imports: nil,
        parents: .toGitRoot,
        userLevel: ["~/.grok/rules/", "~/.claude/rules/", "~/.cursor/rules/"],
        parentFiles: []
    )

    // `cursor-agent` is undocumented: the Cursor CLI's documentation redirects to docs.grok.com. This takes it to
    // read what Grok Build is documented to, and `.cursorrules`, which PR Patrol's adapter has always assumed.
    static let cursor = AgentInstructionSources(
        agent: .cursor, verifiedLocally: false,
        repository: grokRepository + [.init(".cursorrules", load: .unstated, note: "Assumed; not documented.")],
        imports: nil,
        parents: .toGitRoot,
        userLevel: ["~/.grok/rules/", "~/.claude/rules/", "~/.cursor/rules/"],
        parentFiles: []
    )

    // GitHub's custom-instructions pages (docs.github.com), not installed here.
    static let copilot = AgentInstructionSources(
        agent: .copilot, verifiedLocally: false,
        repository: [
            .init("AGENTS.md", example: "app/AGENTS.md", load: .unstated),
            .init("CLAUDE.md", example: "app/CLAUDE.md", load: .unstated),
            .init(".claude/CLAUDE.md", load: .unstated),
            .init("GEMINI.md", example: "app/GEMINI.md", load: .unstated),
            .init(".github/copilot-instructions.md", load: .unstated),
            .init(".github/instructions/**/*.instructions.md", example: ".github/instructions/a/b.instructions.md",
                  load: .onDemand, pathScoped: true, note: "`applyTo` front matter."),
            .init(".claude/rules/**/*.md", example: ".claude/rules/a/b.md", load: .onDemand, pathScoped: true),
        ],
        imports: .init(
            marker: "@", inFiles: ["AGENTS.md", "CLAUDE.md", ".github/copilot-instructions.md"],
            note: "`@path` relative to the file. Not expanded in GEMINI.md or *.instructions.md. "
                + "The two documentation pages disagree on whether absolute paths are allowed."
        ),
        parents: .toGitRoot,
        userLevel: ["~/.copilot/copilot-instructions.md", "~/.copilot/instructions/"],
        parentFiles: []
    )
}
