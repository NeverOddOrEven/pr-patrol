import Foundation

/// Split into Stack (SPEC §7.4): a session on the user's own pull request that rebuilds it as a stack of smaller ones,
/// as its brief proposed, and the checks on what it leaves behind.
public enum SplitSession {
    public static let promptPath = ".prpatrol/split.md"
    public static let resultPath = ".prpatrol/split.json"
    /// What Create has done so far, so that Retry, or the sheet opened again, carries on from there.
    static let createdPath = ".prpatrol/split-created.json"
    static let proposalPath = ".prpatrol/context/split-proposal.json"
    /// The most parts a split may have.
    public static let maxParts = 10

    public static let initialPrompt = "Grill me about splitting this pull request into a stack before you change anything: "
        + "read .prpatrol/split.md and follow it exactly."

    /// Part `part`'s branch, from part 2: the original branch's name plus digits, so it is as safe in a command.
    public static func branch(_ original: String, part: Int) -> String { "\(original)-part-\(part)" }

    /// Matches every name `branch(_:part:)` makes, and some it doesn't, which `parts(_:in:)` leaves out.
    static func pattern(_ original: String) -> String { "refs/heads/\(original)-part-*" }

    /// The split's branches in `git ls-remote` output, with their heads.
    static func parts(_ original: String, in output: String) -> [String: String] {
        var heads: [String: String] = [:]
        for line in output.split(separator: "\n") {
            let fields = line.split(separator: "\t", maxSplits: 1).map(String.init)
            guard fields.count == 2, fields[1].hasPrefix("refs/heads/") else { continue }
            let name = String(fields[1].dropFirst("refs/heads/".count))
            guard name.hasPrefix("\(original)-part-"), Int(name.dropFirst("\(original)-part-".count)) != nil else { continue }
            heads[name] = fields[0]
        }
        return heads
    }

    /// The run whose brief describes `pr` as it is now, when that brief is valid, from its runs newest first: the
    /// brief the Brief shows as current.
    public static func currentBriefRun(_ runs: [RunRecord], pr: PRRecord) -> RunRecord? {
        guard let run = runs.first(where: { $0.briefState == .valid || $0.briefState == .invalid }), run.briefState == .valid,
              !BriefStanding.changed(since: run, pr: pr)
        else { return nil }
        return run
    }

    /// The brief of `pr`'s current content, when it is valid.
    static func currentBrief(_ pr: PRRecord, state: StateStore, paths: AppPaths) async throws -> BriefDocument? {
        guard let run = currentBriefRun(try await state.runs(prKey: pr.key), pr: pr) else { return nil }
        return RunArtifacts(paths.runDirectory(for: pr.ref, runID: run.id)).briefData.flatMap { try? BriefParser.parse($0) }
    }

    /// Why Split into Stack can't start on `pr`, or nil.
    /// - Parameters:
    ///   - prs: The repository's pull requests, to tell whether one is stacked on it.
    ///   - existing: The split's branch names already on GitHub, when known.
    public static func unavailable(
        pr: PRRecord, proposal: BriefSplit?, prs: [PRRecord], hasSession: Bool, existing: [String] = []
    ) -> String? {
        guard pr.isMine else { return "Only your own pull request can be split." }
        guard pr.state == .open else { return "It isn't open." }
        guard proposal != nil else { return "The brief of its current content proposes no split." }
        guard pr.headRepository?.caseInsensitiveCompare(pr.repo) == .orderedSame else {
            return "Its branch is in a fork. A stack is made only of branches in \(pr.repo) itself."
        }
        if let problem = PushTarget.make(for: pr).problem { return problem }
        if let above = PRStacks.find(in: prs).first(where: { $0.member(pr.key) != nil })?.children(of: pr.key).first {
            return "#\(above.number) is stacked on it."
        }
        if hasSession { return "It has a session open. End it first." }
        if !existing.isEmpty {
            let names = existing.sorted().map { "`\($0)`" }.joined(separator: ", ")
            return "\(names) already \(existing.count == 1 ? "exists" : "exist") on GitHub, and PR Patrol names the parts itself. "
                + "Delete or rename \(existing.count == 1 ? "it" : "them") first."
        }
        return nil
    }

    /// What the agent is told of the proposal, in `split-proposal.json`.
    struct ProposalContext: Encodable {
        struct Group: Encodable {
            var id: String
            var title: String
            var note: String
            /// "a.py:2-4", or a path alone for every change to the file.
            var locations: [String]
        }

        struct Part: Encodable {
            var part: Int
            var branch: String
            var title: String
            var summary: String
            var groups: [Group]
        }

        var reason: String
        var parts: [Part]
        /// The instruction the brief wrote for an author's agent.
        var instruction: String
        var startHead: String
    }

    static func context(_ split: BriefSplit, brief: BriefDocument, branch original: String, head: String) -> ProposalContext {
        let parts = split.parts.enumerated().map { index, part in
            ProposalContext.Part(
                part: index + 1, branch: index == 0 ? original : branch(original, part: index + 1), title: part.title,
                summary: part.summary,
                groups: part.groups.compactMap { id in
                    brief.group(id).map { .init(id: $0.id, title: $0.title, note: $0.note, locations: $0.locations.map(\.label)) }
                }
            )
        }
        return ProposalContext(reason: split.reason, parts: parts, instruction: split.prompt, startHead: head)
    }
}

/// `.prpatrol/split.json`: what a Split into Stack session made, from the bottom up. The first part is the original
/// pull request, with its new title and description; the others become new pull requests.
public struct SplitFile: Codable, Equatable, Sendable {
    public struct Part: Codable, Equatable, Sendable {
        public var branch: String
        public var head: String
        public var title: String
        public var description: String

        public init(branch: String, head: String, title: String, description: String) {
            self.branch = branch
            self.head = head
            self.title = title
            self.description = description
        }
    }

    public var schemaVersion: Int
    public var parts: [Part]

    public init(parts: [Part]) {
        schemaVersion = 1
        self.parts = parts
    }

    public static let sizeLimit = 300_000
    /// GitHub's limit on a pull request's title.
    static let titleLimit = 256
    /// Leaves room under GitHub's 65,536 characters for what PR Patrol adds to a description.
    static let descriptionLimit = 60_000

    /// Validates the file as the session left it, for a split of `original`, and redacts known token patterns from
    /// the text that will go to GitHub.
    public static func parse(_ data: Data, original: String) throws -> SplitFile {
        guard data.count <= sizeLimit else { throw RunError("split.json is larger than \(sizeLimit) bytes.") }
        let file: SplitFile
        do {
            file = try JSONDecoder().decode(SplitFile.self, from: data)
        } catch let error as DecodingError {
            throw RunError("split.json isn't in the format the session was given: \(FindingsParser.describe(error, file: "split.json"))")
        }
        var problems: [String] = []
        if file.schemaVersion != 1 { problems.append("schemaVersion must be 1.") }
        if file.parts.count < 2 { problems.append("A split needs two parts or more.") }
        if file.parts.count > SplitSession.maxParts { problems.append("A split has at most \(SplitSession.maxParts) parts.") }
        for (index, part) in file.parts.enumerated() {
            let label = "parts[\(index)]"
            let expected = index == 0 ? original : SplitSession.branch(original, part: index + 1)
            if part.branch != expected { problems.append("\(label): branch must be \(expected).") }
            if part.head.wholeMatch(of: /[0-9a-f]{40}([0-9a-f]{24})?/) == nil { problems.append("\(label): head must be a full commit id.") }
            let title = part.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if title.isEmpty { problems.append("\(label): title is empty.") }
            if title.count > titleLimit { problems.append("\(label): title is longer than \(titleLimit) characters.") }
            if part.description.count > descriptionLimit {
                problems.append("\(label): description is longer than \(descriptionLimit) characters.")
            }
        }
        guard problems.isEmpty else { throw RunError("split.json: " + problems.joined(separator: " ")) }
        var cleaned = file
        let redactor = Redactor()
        for index in cleaned.parts.indices {
            cleaned.parts[index].title = redactor.redact(cleaned.parts[index].title)
                .split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            cleaned.parts[index].description = redactor.redact(cleaned.parts[index].description)
        }
        return cleaned
    }
}

/// A split ready for the Create Stack sheet, as checked against GitHub when its session ended.
public struct SplitResult: Equatable, Sendable {
    public struct Part: Equatable, Sendable, Identifiable {
        /// From 1, the bottom.
        public var index: Int
        public var branch: String
        /// On GitHub, or as the file says when it isn't there.
        public var head: String
        public var title: String
        public var description: String

        public var id: Int { index }
    }

    public var prKey: String
    public var number: Int
    /// The original's base branch, which part 1 keeps.
    public var baseRef: String
    public var isDraft: Bool
    /// The original's head when the session started.
    public var startHead: String
    public var parts: [Part]
    /// What looks wrong. Creating then takes a second click.
    public var warnings: [String]
    /// Why nothing can be created yet, such as a part that isn't on GitHub.
    public var blocked: String?
    /// The pull requests already created, by branch.
    public var created: [String: Int] = [:]
    /// Whether the original's title and description were updated.
    public var originalUpdated = false
    /// What making the agent's titles and descriptions safe changed, and what a description may still load.
    public var safeguards = SafeguardReport()

    public var isDone: Bool { originalUpdated && parts.dropFirst().allSatisfy { created[$0.branch] != nil } }

    /// GitHub's limit on a description.
    static let bodyLimit = 65_536

    /// A description with what PR Patrol adds to it.
    static func body(_ description: String, trailer: String, part: Int) throws -> String {
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = text.isEmpty ? trailer : "\(text)\n\n---\n\n\(trailer)"
        guard body.count <= bodyLimit else { throw RunError("Part \(part)'s description is too long for GitHub. Shorten it and try again.") }
        return body
    }

    /// "The rest of the stack: #12 (part 2) and #13 (part 3)."
    var restOfStack: String {
        let items = parts.dropFirst().compactMap { part in created[part.branch].map { "#\($0) (part \(part.index))" } }
        guard let last = items.last else { return "" }
        let list = items.count == 1 ? last : items.dropLast().joined(separator: ", ") + " and " + last
        return " The rest of the stack: \(list)."
    }
}

extension SplitResult: Identifiable {
    public var id: String { prKey }
}

/// `split-created.json`.
struct SplitProgress: Codable, Equatable {
    var created: [String: Int] = [:]
    var originalUpdated = false
}

/// How a Split into Stack session ended.
public enum SplitEnding: Equatable, Sendable {
    /// It wrote no `split.json`. The split's new branches on GitHub, with their heads.
    case nothing(pushed: [String: String])
    case invalid(String)
    case ready(SplitResult)

    /// Said when there is no sheet to show.
    public func notice(number: Int) -> String? {
        switch self {
        case .ready: return nil
        case .invalid(let problem): return "The Split into Stack session on #\(number) left a split.json PR Patrol can't use, so nothing was created. \(problem)"
        case .nothing(let pushed):
            let start = "The Split into Stack session on #\(number) ended without writing split.json, so nothing was created."
            guard !pushed.isEmpty else { return start + " It pushed no new branches." }
            let branches = pushed.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
                .map { "`\($0.key)` at \(shortSHA($0.value))" }.joined(separator: ", ")
            return start + " On GitHub: \(branches)."
        }
    }
}

/// What the mirror found of a split's branches.
struct SplitGitCheck: Equatable, Sendable {
    /// Each part's head on GitHub, by branch. A branch that isn't there is missing.
    var heads: [String: String]
    /// Branches, from part 2, whose head doesn't contain the head of the part below.
    var notOnBelow: [String] = []
    /// `git diff --stat` from the start to the top part, when their trees differ.
    var treeDifference: String?
    /// Why the trees couldn't be compared.
    var uncompared: String?
}

extension SplitResult {
    /// The agent's titles and descriptions are made safe here, where they come in, so that the sheet shows exactly
    /// what will be sent and what the user then types is sent as typed.
    static func make(file: SplitFile, check: SplitGitCheck, pr: PRRecord, startHead: String, policy: SafeguardPolicy) -> SplitResult {
        var warnings: [String] = []
        var missing: [String] = []
        var report = SafeguardReport()
        // A title is plain text: nothing in it renders, so only a mention and PR Patrol's marker matter there.
        func title(_ text: String) -> String {
            let safe = (policy.mentions ? text : Safeguards.mentions(text, &report))
                .replacingOccurrences(of: "<!-- prpatrol", with: "<!-- (prpatrol)")
            return String(safe.prefix(SplitFile.titleLimit))
        }
        func description(_ text: String) -> String {
            let safe = CommentRenderer.safe(text, policy: policy)
            report += safe.report
            report += SafeguardReport(wouldLoad: RenderCheck.wouldLoad(in: safe.text, policy: policy))
            return safe.text
        }
        let parts = file.parts.enumerated().map { index, part in
            let onGitHub = check.heads[part.branch]
            if onGitHub == nil {
                missing.append(part.branch)
            } else if onGitHub != part.head {
                warnings.append("`\(part.branch)` is at \(shortSHA(onGitHub!)) on GitHub, not \(shortSHA(part.head)) as split.json says. "
                    + "The pull request will hold what is on GitHub.")
            }
            return Part(
                index: index + 1, branch: part.branch, head: onGitHub ?? part.head, title: title(part.title),
                description: description(part.description)
            )
        }
        for branch in check.notOnBelow {
            let index = parts.first { $0.branch == branch }?.index ?? 0
            warnings.append("Part \(index), `\(branch)`, isn't built on part \(index - 1): it doesn't contain that part's head.")
        }
        if let difference = check.treeDifference {
            warnings.append("The top part's code isn't the original's (\(shortSHA(startHead))). Something would be lost or added:\n\(difference)")
        }
        if let uncompared = check.uncompared { warnings.append("Couldn't compare the top part's code with the original's: \(uncompared)") }
        let blocked = missing.isEmpty ? nil
            : "\(missing.map { "`\($0)`" }.joined(separator: ", ")) \(missing.count == 1 ? "isn't" : "aren't") on GitHub. Push, then check again."
        var result = SplitResult(
            prKey: pr.key, number: pr.number, baseRef: pr.baseRef, isDraft: pr.isDraft, startHead: startHead, parts: parts,
            warnings: warnings, blocked: blocked
        )
        result.safeguards = report
        return result
    }
}
