import Foundation

public struct RunRequest: Codable, Sendable {
    public var prKey: String
    /// Nil uses the repository's default harness.
    public var harnessID: String?
    /// The run layer of the settings precedence.
    public var overrides: SettingsOverride
    /// Base-branch instruction files to leave out for this run. Only subtracts.
    public var excludedInstructions: [String]
    /// Whether to tell the review about the PR's stack; nil follows the repository.
    public var stackAware: Bool?
    /// Whether the review writes a Change Brief; nil follows the harness.
    public var brief: Bool?
    /// Started by the user, who is there to steer it: it runs in a terminal whatever `review.mode`, the harness or the
    /// overrides say. Only reviews PR Patrol starts on its own go by those.
    public var attended: Bool
    /// Who is starting it. It sets the run's place in the queue: the user's runs go ahead of waiting automatic ones.
    public var trigger: RunTrigger

    public init(
        prKey: String, harnessID: String? = nil, overrides: SettingsOverride = SettingsOverride(), excludedInstructions: [String] = [],
        stackAware: Bool? = nil, brief: Bool? = nil, attended: Bool = true, trigger: RunTrigger = .manual
    ) {
        self.prKey = prKey
        self.harnessID = harnessID
        self.overrides = overrides
        self.excludedInstructions = excludedInstructions
        self.stackAware = stackAware
        self.brief = brief
        self.attended = attended
        self.trigger = trigger
    }

    // A request kept before a trigger existed (a review waiting for a terminal) is still read: it was the user's.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        prKey = try values.decode(String.self, forKey: .prKey)
        harnessID = try values.decodeIfPresent(String.self, forKey: .harnessID)
        overrides = try values.decode(SettingsOverride.self, forKey: .overrides)
        excludedInstructions = try values.decode([String].self, forKey: .excludedInstructions)
        stackAware = try values.decodeIfPresent(Bool.self, forKey: .stackAware)
        brief = try values.decodeIfPresent(Bool.self, forKey: .brief)
        attended = try values.decode(Bool.self, forKey: .attended)
        trigger = try values.decodeIfPresent(RunTrigger.self, forKey: .trigger) ?? .manual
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
            stackAware: run.stackAware, brief: run.brief
        )
    }
}

extension RunRequest {
    /// A run that a quit found waiting for a place, put back: the same review, started again by the same trigger. It
    /// is unattended, which `init(repeating:)` doesn't say (it defaults to attended, which would open a terminal).
    public init(puttingBack run: RunRecord) {
        self.init(repeating: run)
        attended = false
        trigger = run.trigger
    }
}

/// What became of one pull request when the branch of the one it is stacked on moved.
public struct StackRebaseStep: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        /// GitHub rebased it. How its change or commit count differs from before, when it does.
        case rebased(changed: String?)
        case upToDate
        /// GitHub took the rebase, but the branch hadn't moved when PR Patrol last looked.
        case pending
        /// Nothing was changed, and it is for a session, which `onto` says how to rebase. Why, as the end of a sentence.
        case needsSession(String)
        /// Nothing was changed. Why, as the end of a sentence.
        case stopped(String)
        /// Not tried, because the pull request with this number, below it, didn't get rebased.
        case leftAlone(because: Int)
    }

    public var key: String
    public var number: Int
    public var outcome: Outcome
    /// For one handed to a session: the new head below it, and the head it was built on.
    public var onto: RebaseOnto?

    public init(key: String, number: Int, outcome: Outcome, onto: RebaseOnto? = nil) {
        self.key = key
        self.number = number
        self.outcome = outcome
        self.onto = onto
    }

    /// Whether the pull requests stacked on this one are left as they are.
    var holdsBackTheStack: Bool {
        switch outcome {
        case .pending, .needsSession, .stopped: true
        case .rebased, .upToDate, .leftAlone: false
        }
    }

    /// What asking GitHub to rebase one stacked pull request came to, and where those stacked on it go next, if anywhere.
    /// - Parameter builtOn: The head its own children were built on, when that isn't the head GitHub rebased it from.
    static func after(
        _ member: PRStack.Member, result: Result<GitHubRebase, any Error>, onto: RebaseOnto, builtOn: String? = nil
    ) -> (StackRebaseStep, RebaseOnto?) {
        func step(_ outcome: Outcome, onto: RebaseOnto? = nil) -> StackRebaseStep {
            StackRebaseStep(key: member.key, number: member.number, outcome: outcome, onto: onto)
        }
        switch result {
        case .success(.rebased(let from, let to?, let changed)):
            return (step(.rebased(changed: changed)), RebaseOnto(new: to, old: builtOn ?? from))
        case .success(.rebased(_, nil, _)):
            return (step(.pending), nil)
        // Already building on it, so does everything stacked on it.
        case .success(.upToDate):
            return (step(.upToDate), nil)
        case .success(.needsSession(let why)):
            return (step(.needsSession(why), onto: onto), nil)
        case .failure(let error as RunError) where error.activeRunID != nil:
            return (step(.stopped("it has a session open")), nil)
        case .failure(let error):
            return (step(.stopped(error.localizedDescription)), nil)
        }
    }

    /// Everything stacked on `member`, which held them back.
    static func leftAlone(above member: PRStack.Member, in stack: PRStack) -> [StackRebaseStep] {
        var steps: [StackRebaseStep] = []
        var frontier = [member.key]
        while !frontier.isEmpty {
            let key = frontier.removeFirst()
            for child in stack.children(of: key) {
                steps.append(StackRebaseStep(key: child.key, number: child.number, outcome: .leftAlone(because: member.number)))
                frontier.append(child.key)
            }
        }
        return steps
    }

    /// The ones a session is to rebase, each onto the new head below it.
    public static func forSessions(_ steps: [StackRebaseStep]) -> [StackRebaseStep] {
        steps.filter { if case .needsSession = $0.outcome { $0.onto != nil } else { false } }
    }

    /// "GitHub rebased #13 and #14 onto it too. #15 is for a session: …", for after the first one's notice.
    public static func summary(_ steps: [StackRebaseStep]) -> String {
        var parts: [String] = []
        let rebased = steps.compactMap { if case .rebased = $0.outcome { $0.number } else { nil } }
        if !rebased.isEmpty { parts.append("GitHub rebased \(CommentRenderer.list(rebased)) onto it too.") }
        for step in steps {
            if case .rebased(let changed?) = step.outcome {
                parts.append("Check #\(step.number): \(changed).")
            }
        }
        let current = steps.compactMap { $0.outcome == .upToDate ? $0.number : nil }
        if !current.isEmpty { parts.append("\(CommentRenderer.list(current)) already built on it.") }
        for step in steps {
            let above = steps.compactMap { other -> Int? in
                if case .leftAlone(let because) = other.outcome, because == step.number { return other.number }
                return nil
            }
            let one = above.count == 1
            let left = above.isEmpty ? "" : " \(CommentRenderer.list(above)), stacked on it, \(one ? "was" : "were") left as \(one ? "it was" : "they were")"
            switch step.outcome {
            case .pending:
                parts.append("GitHub took the rebase of #\(step.number) but hadn't moved its branch when PR Patrol last looked."
                    + (left.isEmpty ? "" : left + "."))
            case .needsSession(let why):
                parts.append("#\(step.number) is for a session: \(why)."
                    + (left.isEmpty ? "" : left + " until it is pushed."))
            case .stopped(let why):
                parts.append("#\(step.number) wasn't rebased: \(why)." + (left.isEmpty ? "" : left + "."))
            case .rebased, .upToDate, .leftAlone:
                break
            }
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
public enum SessionKind: String, Codable, Sendable {
    /// A review, with a run record.
    case review
    /// Grills the user about the open review feedback, then fixes it on the pull request's branch.
    case fix
    /// As `fix`, for several pull requests of a stack at once, each on its own branch.
    case fixStack
    /// On the pull request's branch with no task: the user says what to do.
    case blank
    /// Rebases the pull request's branch onto its base branch and pushes it, without asking first.
    case rebase
    /// Rebuilds the user's own pull request as a stack, as its brief proposed (SPEC §7.4).
    case split

    static let fixPrefix = "fix-"
    static let fixStackPrefix = "fixstack-"
    static let blankPrefix = "session-"
    static let rebasePrefix = "rebase-"
    static let splitPrefix = "split-"

    /// Told from the session's id, so that it can be after the session has ended.
    public static func of(runID: String) -> SessionKind {
        runID.hasPrefix(fixPrefix) ? .fix
            : runID.hasPrefix(fixStackPrefix) ? .fixStack
            : runID.hasPrefix(blankPrefix) ? .blank
            : runID.hasPrefix(rebasePrefix) ? .rebase
            : runID.hasPrefix(splitPrefix) ? .split : .review
    }

    /// Works in the pull request's fix worktree, on its branch, and keeps a `BranchSessionRecord` rather than a run record.
    public var isOnBranch: Bool { self != .review }

    /// Its ending is followed by rebasing the pull requests stacked on any branch it moved: it was started to move them.
    public var carriesTheStack: Bool { self == .rebase || self == .fixStack }

    var idPrefix: String {
        switch self {
        case .review: ""
        case .fix: Self.fixPrefix
        case .fixStack: Self.fixStackPrefix
        case .blank: Self.blankPrefix
        case .rebase: Self.rebasePrefix
        case .split: Self.splitPrefix
        }
    }
}

public struct SessionInfo: Equatable, Sendable, Identifiable {
    public var runID: String
    public var prKey: String
    public var mode: SessionMode
    public var kind: SessionKind = .review
    /// For a session on the branch: the head of each pull request it may push to, on GitHub, when it started.
    public var startHeads: [String: String] = [:]
    /// For a pull request held by a Fix Stack session started on another: that one's key, where its terminal is.
    public var heldBy: String?

    /// The pull request whose terminal shows the session.
    public var shownOn: String { heldBy ?? prKey }

    public var id: String { "\(runID) \(prKey)" }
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

/// The latest `brief.json` of a run, or why it can't be used.
public struct BriefSnapshot: Equatable, Sendable {
    public var runID: String
    public var prKey: String
    public var document: BriefDocument?
    public var problem: String?

    public init(runID: String, prKey: String, document: BriefDocument? = nil, problem: String? = nil) {
        self.runID = runID
        self.prKey = prKey
        self.document = document
        self.problem = problem
    }

    static func read(_ result: Result<Data, any Error>, runID: String, prKey: String) -> BriefSnapshot {
        do {
            return BriefSnapshot(runID: runID, prKey: prKey, document: try BriefParser.parse(try result.get()))
        } catch {
            return BriefSnapshot(runID: runID, prKey: prKey, problem: error.localizedDescription)
        }
    }
}

public enum RunUpdate: Sendable {
    /// Runs or open sessions changed.
    case changed
    case findings(FindingsSnapshot)
    /// A new version of a run's Change Brief.
    case brief(BriefSnapshot)
    case event(prKey: String, PatrolEvent)
    /// Progress from a headless run.
    case output(runID: String, text: String)
    /// A fix session ended and its answers file was read: what it made, or why nothing is ready to post.
    case answers(runID: String, prKey: String, notice: String)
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
