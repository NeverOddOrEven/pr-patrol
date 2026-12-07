import Foundation

public struct RunRequest: Sendable {
    public var prKey: String
    /// Nil uses the repository's default harness.
    public var harnessID: String?
    /// The run layer of the settings precedence.
    public var overrides: SettingsOverride
    /// Base-branch instruction files to leave out for this run. Only subtracts.
    public var excludedInstructions: [String]
    /// Whether to tell the review about the PR's stack; nil follows the repository.
    public var stackAware: Bool?

    public init(
        prKey: String, harnessID: String? = nil, overrides: SettingsOverride = SettingsOverride(), excludedInstructions: [String] = [],
        stackAware: Bool? = nil
    ) {
        self.prKey = prKey
        self.harnessID = harnessID
        self.overrides = overrides
        self.excludedInstructions = excludedInstructions
        self.stackAware = stackAware
    }
}

extension RunRequest {
    /// The same review again. The agent, mode and post mode are pinned to what the run used, so that
    /// findings meant to be held for you can't go out because a default says otherwise.
    public init(repeating run: RunRecord) {
        var overrides = run.overrides ?? SettingsOverride()
        overrides.agent = run.agent
        overrides.mode = run.mode
        overrides.postMode = run.postMode
        self.init(
            prKey: run.prKey, harnessID: run.harnessId, overrides: overrides, excludedInstructions: run.excludedInstructions ?? [],
            stackAware: run.stackAware
        )
    }
}

/// What became of one pull request when the one it is stacked on was rebased.
public struct StackRebaseStep: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case pushed(commits: Int)
        case upToDate
        /// Nothing was changed. Why, as the end of a sentence.
        case stopped(String)
        /// Not tried, because the pull request with this number, below it, stopped.
        case leftAlone(because: Int)
    }

    public var number: Int
    public var outcome: Outcome

    public init(number: Int, outcome: Outcome) {
        self.number = number
        self.outcome = outcome
    }

    /// What a rebase of one stacked pull request came to, and where those stacked on it go next, if anywhere.
    static func after(
        _ member: PRStack.Member, result: Result<DirectRebase, any Error>, onto: RebaseOnto
    ) -> (StackRebaseStep, RebaseOnto?) {
        switch result {
        case .success(.pushed(let from, let to, let commits)):
            return (StackRebaseStep(number: member.number, outcome: .pushed(commits: commits)), RebaseOnto(new: to, old: from))
        // Already building on it, so does everything stacked on it.
        case .success(.upToDate):
            return (StackRebaseStep(number: member.number, outcome: .upToDate), nil)
        case .success(.needsSession(let why)):
            return (StackRebaseStep(number: member.number, outcome: .stopped(why)), nil)
        case .failure(let error as RunError) where error.activeRunID != nil:
            return (StackRebaseStep(number: member.number, outcome: .stopped("it has a session open")), nil)
        case .failure(let error):
            return (StackRebaseStep(number: member.number, outcome: .stopped(error.localizedDescription)), nil)
        }
    }

    /// Everything stacked on `member`, which stopped.
    static func leftAlone(above member: PRStack.Member, in stack: PRStack) -> [StackRebaseStep] {
        var steps: [StackRebaseStep] = []
        var frontier = [member.key]
        while !frontier.isEmpty {
            let key = frontier.removeFirst()
            for child in stack.children(of: key) {
                steps.append(StackRebaseStep(number: child.number, outcome: .leftAlone(because: member.number)))
                frontier.append(child.key)
            }
        }
        return steps
    }

    /// "#13 and #14 rebased too. #15 needs you: the rebase stopped partway…", for after the first one's notice.
    public static func summary(_ steps: [StackRebaseStep]) -> String {
        var parts: [String] = []
        let pushed = steps.compactMap { if case .pushed = $0.outcome { $0.number } else { nil } }
        if !pushed.isEmpty { parts.append("\(CommentRenderer.list(pushed)) rebased onto it and pushed too.") }
        let current = steps.compactMap { $0.outcome == .upToDate ? $0.number : nil }
        if !current.isEmpty { parts.append("\(CommentRenderer.list(current)) already built on it.") }
        for step in steps {
            guard case .stopped(let why) = step.outcome else { continue }
            let above = steps.compactMap { other -> Int? in
                if case .leftAlone(let because) = other.outcome, because == step.number { return other.number }
                return nil
            }
            parts.append("#\(step.number) wasn't rebased: \(why)."
                + (above.isEmpty ? "" : " \(CommentRenderer.list(above)), stacked on it, \(above.count == 1 ? "was" : "were") left as \(above.count == 1 ? "it was" : "they were")."))
        }
        return parts.joined(separator: " ")
    }
}

/// An interactive session for the app to host in a terminal.
public struct TerminalLaunch: Sendable, Identifiable {
    public var runID: String
    public var prKey: String
    public var executable: String
    public var arguments: [String]
    public var environment: [String: String]
    public var directory: URL
    public var transcript: URL
    public var redactor: Redactor

    public var id: String { runID }

    /// The command for a pseudo-terminal host that ignores a failure to change directory: this
    /// way a session never starts anywhere but its worktree. Nothing is spliced into the script.
    public var guardedCommand: (executable: String, arguments: [String]) {
        ("/bin/sh", ["-c", #"cd -- "$1" || exit 126; shift; exec "$@""#, "prpatrol", directory.path, executable] + arguments)
    }
}

public enum RunStart: Sendable {
    case terminal(TerminalLaunch)
    case background(runID: String)

    public var runID: String {
        switch self {
        case .terminal(let launch): launch.runID
        case .background(let runID): runID
        }
    }
}

/// A review, or one of the sessions on the pull request's branch, which keep no run record.
public enum SessionKind: Sendable {
    /// A review, with a run record.
    case review
    /// Grills the user about the open review feedback, then fixes it on the pull request's branch.
    case fix
    /// On the pull request's branch with no task: the user says what to do.
    case blank
    /// Rebases the pull request's branch onto its base branch and pushes it, without asking first.
    case rebase

    static let fixPrefix = "fix-"
    static let blankPrefix = "session-"
    static let rebasePrefix = "rebase-"

    /// Told from the session's id, so that it can be after the session has ended.
    public static func of(runID: String) -> SessionKind {
        runID.hasPrefix(fixPrefix) ? .fix
            : runID.hasPrefix(blankPrefix) ? .blank
            : runID.hasPrefix(rebasePrefix) ? .rebase : .review
    }

    /// Works in the pull request's fix worktree, on its branch, and keeps no run record.
    public var isOnBranch: Bool { self != .review }

    var idPrefix: String {
        switch self {
        case .review: ""
        case .fix: Self.fixPrefix
        case .blank: Self.blankPrefix
        case .rebase: Self.rebasePrefix
        }
    }
}

public struct SessionInfo: Equatable, Sendable, Identifiable {
    public var runID: String
    public var prKey: String
    public var mode: SessionMode
    public var kind: SessionKind = .review

    public var id: String { runID }
}

/// The latest `findings.json` of a run, or why it can't be used.
public struct FindingsSnapshot: Equatable, Sendable {
    public var runID: String
    public var prKey: String
    public var document: FindingsDocument?
    public var problem: String?

    public init(runID: String, prKey: String, document: FindingsDocument? = nil, problem: String? = nil) {
        self.runID = runID
        self.prKey = prKey
        self.document = document
        self.problem = problem
    }
}

public enum RunUpdate: Sendable {
    /// Runs or open sessions changed.
    case changed
    case findings(FindingsSnapshot)
    case event(prKey: String, PatrolEvent)
    /// Progress from a headless run.
    case output(runID: String, text: String)
}

public struct RunError: LocalizedError, Equatable {
    public let message: String
    /// Set when the PR already has a session.
    public var activeRunID: String?

    public init(_ message: String, activeRunID: String? = nil) {
        self.message = message
        self.activeRunID = activeRunID
    }

    public var errorDescription: String? { message }
}
