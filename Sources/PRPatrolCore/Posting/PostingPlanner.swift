import Foundation

/// A PR Patrol thread already on the PR: one whose first comment the viewer wrote with a marker.
public struct ExistingThread: Equatable, Sendable {
    public var threadID: String
    public var commentID: Int?
    public var fingerprint: String
    public var isResolved: Bool
    /// PR Patrol confirmed it fixed.
    public var resolvedByPRPatrol: Bool
    /// The quoted code has changed since, so a match is a new problem.
    public var quoteChanged: Bool
    /// Runs that have already replied that it is fixed.
    public var fixedReplyRuns: Set<String>
    /// Pull requests stacked above that PR Patrol has already said deal with it.
    public var laterReplies: Set<Int>

    public init(
        threadID: String, commentID: Int?, fingerprint: String, isResolved: Bool = false,
        resolvedByPRPatrol: Bool = false, quoteChanged: Bool = false, fixedReplyRuns: Set<String> = [],
        laterReplies: Set<Int> = []
    ) {
        self.threadID = threadID
        self.commentID = commentID
        self.fingerprint = fingerprint
        self.isResolved = isResolved
        self.resolvedByPRPatrol = resolvedByPRPatrol
        self.quoteChanged = quoteChanged
        self.fixedReplyRuns = fixedReplyRuns
        self.laterReplies = laterReplies
    }
}

/// Choices made while triaging.
public struct Triage: Codable, Equatable, Sendable {
    public var excludedFindings: Set<String>
    public var excludedResolutions: Set<String>
    /// Findings as rewritten by hand, by id.
    public var edits: [String: ReviewFinding]
    /// The findings those choices were made about, as they read at the time.
    private var basis: [String: ReviewFinding] = [:]
    /// Brief entries left out, by fingerprint, which a rewrite of the brief keeps for the same text.
    public var excludedBrief: Set<String> = []
    /// Resolve answers as rewritten by hand, by thread id. The answer as drafted is kept beside each, as `basis` keeps a
    /// finding, so that a run which answers the thread differently doesn't inherit the edit.
    public var replyEdits: [String: String] = [:]
    private var replyBasis: [String: String] = [:]

    public init(
        excludedFindings: Set<String> = [], excludedResolutions: Set<String> = [], edits: [String: ReviewFinding] = [:],
        excludedBrief: Set<String> = []
    ) {
        self.excludedFindings = excludedFindings
        self.excludedResolutions = excludedResolutions
        self.edits = edits
        self.excludedBrief = excludedBrief
    }

    enum CodingKeys: String, CodingKey {
        case excludedFindings, excludedResolutions, edits, basis, excludedBrief, replyEdits, replyBasis
    }

    // Choices saved before brief entries existed are still read.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        excludedFindings = try values.decode(Set<String>.self, forKey: .excludedFindings)
        excludedResolutions = try values.decode(Set<String>.self, forKey: .excludedResolutions)
        edits = try values.decode([String: ReviewFinding].self, forKey: .edits)
        basis = try values.decodeIfPresent([String: ReviewFinding].self, forKey: .basis) ?? [:]
        excludedBrief = try values.decodeIfPresent(Set<String>.self, forKey: .excludedBrief) ?? []
        replyEdits = try values.decodeIfPresent([String: String].self, forKey: .replyEdits) ?? [:]
        replyBasis = try values.decodeIfPresent([String: String].self, forKey: .replyBasis) ?? [:]
    }

    /// Rewrites the answer to a thread. `drafted` is the answer as the agent wrote it; an edit that says the same, or
    /// nothing, goes back to it.
    public mutating func editReply(thread: String, drafted: String, to text: String?) {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed, !trimmed.isEmpty, trimmed != drafted {
            replyEdits[thread] = trimmed
            replyBasis[thread] = drafted
        } else {
            replyEdits[thread] = nil
            replyBasis[thread] = nil
        }
    }

    /// Applies a choice about a finding, made on it as it was shown. Anything chosen about an
    /// earlier finding under the same id goes first.
    public mutating func choose(about shown: ReviewFinding, _ change: (inout Triage) -> Void) {
        if let earlier = basis[shown.id], earlier != shown {
            excludedFindings.remove(shown.id)
            edits[shown.id] = nil
        }
        change(&self)
        basis[shown.id] = excludedFindings.contains(shown.id) || edits[shown.id] != nil ? shown : nil
    }

    /// Without the choices about findings that have since been rewritten: agents reuse ids.
    public func current(for document: FindingsDocument) -> Triage {
        var copy = self
        for (id, original) in basis where document.findings.first(where: { $0.id == id }) != original {
            copy.excludedFindings.remove(id)
            copy.edits[id] = nil
            copy.basis[id] = nil
        }
        for (thread, drafted) in replyBasis {
            let now = document.resolutions.first { $0.threadId == thread }?.answer?.reply
            if now != drafted {
                copy.replyEdits[thread] = nil
                copy.replyBasis[thread] = nil
            }
        }
        return copy
    }
}

public enum BodyReason: Equatable, Sendable, CaseIterable {
    case unanchored, outsideDiff, excludedPath, belowSeverity, overLimit
    /// Low or nit, and dealt with by a pull request stacked above.
    case laterInStack
}

public enum SkipReason: Equatable, Sendable {
    case duplicate, dismissed, alreadyPosted, triagedOut
    /// The user said not to raise this again on the pull request.
    case dismissedByYou
    /// The review body was full. Not sent, so a later post can carry it.
    case noRoom
    /// Below the confidence floor of an automatic post. Not recorded, so a post that waives the floor can send it;
    /// and not `triagedOut`, which is the user's choice.
    case belowFloor
}

public enum Placement: Equatable, Sendable {
    case inline
    case body(BodyReason)
    case skipped(SkipReason)
}

public struct PlannedFinding: Equatable, Sendable, Identifiable {
    public var finding: ReviewFinding
    public var fingerprint: String
    public var placement: Placement
    /// Where it anchors, which is nil if the quote wasn't found.
    public var anchor: Anchor?
    /// Set when a pull request stacked above deals with it, and the run's stack bears that out.
    public var later: StackNote?
    /// Why a `laterInStack` the agent gave was set aside.
    public var laterIgnored: String?

    public var id: String { finding.id }
    public var line: Int { anchor?.end ?? finding.line }
}

public struct PlannedReply: Equatable, Sendable, Identifiable {
    public var threadID: String
    public var commentID: Int
    /// Nil when the reply is already there and only resolving remains.
    public var body: String?
    /// False for a reply that a pull request stacked above deals with it, which leaves the thread open.
    public var resolve = true
    /// For a resolve answer to someone's reply: what the agent wrote, and whether the user rewrote it.
    public var drafted: String?
    public var isEdited = false

    public var id: String { threadID }
}

public struct IgnoredResolution: Equatable, Sendable, Identifiable {
    public var resolution: ThreadResolution
    public var reason: String

    public var id: String { resolution.threadId }
}

public struct PostingPlan: Equatable, Sendable {
    public var findings: [PlannedFinding]
    public var review: ReviewRequest?
    /// The same review with every comment moved into the body, for when GitHub rejects one.
    public var fallback: ReviewRequest?
    public var replies: [PlannedReply]
    public var ignored: [IgnoredResolution]
    /// What the brief adds to the body.
    public var brief: [PlannedBriefEntry] = []
    /// What making the agent's text safe to send changed in what this plan sends.
    public var safeguards = SafeguardReport()

    /// Findings an automatic post left out for their confidence.
    public var belowFloorCount: Int { findings.count { $0.placement == .skipped(.belowFloor) } }

    public var briefCount: Int { brief.count(where: \.isSent) }

    public var inlineCount: Int { findings.count { $0.placement == .inline } }
    public var bodyCount: Int { findings.count { if case .body = $0.placement { true } else { false } } }
    public var isEmpty: Bool { review == nil && replies.isEmpty }
}

public struct PostingInput: Sendable {
    public var runID: String
    public var headSha: String
    public var agent: AgentKind
    public var model: String?
    public var document: FindingsDocument
    public var diff: UnifiedDiff
    /// File lines by path and side, for the files findings point into.
    public var files: [DiffSide: [String: [String]]]
    public var threads: [ExistingThread]
    /// PR Patrol threads that were in the run's context, the only ones it may speak to.
    public var contextThreads: Set<String>
    /// Fingerprints this run has already sent.
    public var sent: Set<String>
    public var hasPosted: Bool
    public var review: ReviewConfig
    public var pathExcludes: [String]
    /// `COMMENT`, or nil to leave the review pending.
    public var event: String?
    public var triage: Triage
    /// Fingerprints the user dismissed on this pull request.
    public var dismissals: Set<String>
    /// What the run was told about the stack, if it was.
    public var stack: StackContext?
    /// The run's brief, when it is valid and the pull request is someone else's.
    public var brief: BriefDocument?
    /// Fingerprints of brief entries already in the user's reviews on the pull request.
    public var postedBrief: Set<String> = []
    /// For an automatic post: findings that state a confidence below this are left out, and the rest go. A finding that
    /// states none is posted, since nothing says it is doubtful.
    public var confidenceFloor: Double?
    /// What the "For your agent" block in the review body is made from. Nil where none is written.
    public var fixBrief: FixBriefInput?

    public init(
        runID: String, headSha: String, agent: AgentKind = .claude, model: String? = nil, document: FindingsDocument,
        diff: UnifiedDiff, files: [DiffSide: [String: [String]]] = [:], threads: [ExistingThread] = [],
        contextThreads: Set<String> = [], sent: Set<String> = [], hasPosted: Bool = false,
        review: ReviewConfig = ReviewConfig(), pathExcludes: [String] = [], event: String? = "COMMENT",
        triage: Triage = Triage(), dismissals: Set<String> = [], stack: StackContext? = nil
    ) {
        self.runID = runID
        self.headSha = headSha
        self.agent = agent
        self.model = model
        self.document = document
        self.diff = diff
        self.files = files
        self.threads = threads
        self.contextThreads = contextThreads
        self.sent = sent
        self.hasPosted = hasPosted
        self.review = review
        self.pathExcludes = pathExcludes
        self.event = event
        self.triage = triage
        self.dismissals = dismissals
        self.stack = stack
    }
}

/// Decides what goes where. What it returns is both the preview and what is sent.
public enum PostingPlanner {
    public static func plan(_ input: PostingInput) -> PostingPlan {
        var input = input
        input.triage = input.triage.current(for: input.document)
        let tally = SafeguardTally()
        let excludes = input.pathExcludes.map(PathGlob.init)
        var planned = input.document.findings.map { original -> PlannedFinding in
            var finding = input.triage.edits[original.id] ?? original
            finding.id = original.id
            let file = input.diff.file(finding.path)
            if let file { finding.path = file.path }
            let fingerprint = QuoteText.fingerprint(path: finding.path, category: finding.category, quote: finding.quote)
            let lines = input.files[finding.side]?[finding.path]
            let anchor = lines.flatMap {
                AnchorCorrector.locate(finding, in: $0, preferred: file?.commentable(finding.side) ?? [])
            }
            let (later, laterIgnored) = stackNote(finding, input)
            let placement: Placement
            if let skip = skip(finding.id, fingerprint: fingerprint, confidence: finding.confidence, input) {
                placement = .skipped(skip)
            } else if excludes.contains(where: { $0.matches(finding.path) }) {
                placement = .body(.excludedPath)
            } else if rank(finding.severity) > rank(input.review.minSeverity) {
                placement = .body(.belowSeverity)
            } else if later != nil, rank(finding.severity) > rank(.medium) {
                placement = .body(.laterInStack)
            } else if file == nil {
                placement = .body(.outsideDiff)
            } else if let anchor {
                placement = file?.commentable(finding.side).contains(anchor.end) == true ? .inline : .body(.outsideDiff)
            } else {
                placement = .body(.unanchored)
            }
            return PlannedFinding(
                finding: finding, fingerprint: fingerprint, placement: placement, anchor: anchor,
                later: later, laterIgnored: laterIgnored
            )
        }

        // The limit keeps the most severe findings inline.
        let inline = planned.indices.filter { planned[$0].placement == .inline }
            .sorted { (rank(planned[$0].finding.severity), $0) < (rank(planned[$1].finding.severity), $1) }
        for index in inline.dropFirst(max(0, input.review.maxInlineComments)) {
            planned[index].placement = .body(.overLimit)
        }

        let (replies, ignored) = resolutions(input, tally)
        let fixItems = fixBriefItems(planned, replies: replies, input)
        let brief = (input.brief.map(BriefPosting.entries) ?? []).map { entry in
            var entry = entry
            if input.postedBrief.contains(entry.fingerprint) {
                entry.skipped = .repeated
            } else if input.triage.excludedBrief.contains(entry.fingerprint) {
                entry.skipped = .triagedOut
            }
            return entry
        }
        // New brief entries are new content, and make a review of their own.
        let fresh = planned.contains { if case .skipped = $0.placement { false } else { true } } || brief.contains(where: \.isSent)
        // A first review with nothing at all to report still says so.
        let clean = !input.hasPosted && planned.isEmpty
        guard fresh || clean else {
            var plan = PostingPlan(findings: planned, replies: replies, ignored: ignored, brief: brief)
            plan.safeguards = tally.report
            return plan
        }
        // The fallback says the same in other places, so only the review itself is counted. It is still read for what
        // would load: what one entry leaves open can change how the next is read.
        let review = request(planned, brief, input, fixItems: fixItems, inline: true, tally: tally)
        let spare = SafeguardTally()
        let fallback = planned.contains { $0.placement == .inline }
            ? request(planned, brief, input, fixItems: fixItems, inline: false, tally: spare) : nil
        var plan = PostingPlan(
            findings: markingOmitted(planned, from: review), review: review, fallback: fallback,
            replies: replies, ignored: ignored, brief: markingOmitted(brief, from: review, runID: input.runID)
        )
        plan.safeguards = tally.report + SafeguardReport(wouldLoad: spare.report.wouldLoad)
        return plan
    }

    /// Marks the brief entries `review` has no room for.
    static func markingOmitted(_ brief: [PlannedBriefEntry], from review: ReviewRequest, runID: String) -> [PlannedBriefEntry] {
        let carried = Marker.all(review.body)
        return brief.map { entry in
            guard entry.isSent, !carried.contains(BriefPosting.marker(runID: runID, entry)) else { return entry }
            var omitted = entry
            omitted.skipped = .noRoom
            return omitted
        }
    }

    /// Marks the findings `review` has no room for, going by the markers it carries.
    static func markingOmitted(_ planned: [PlannedFinding], from review: ReviewRequest) -> [PlannedFinding] {
        let carried = Marker.all(review.body) + review.comments.flatMap { Marker.all($0.body) }
        return planned.map { item in
            if case .skipped = item.placement { return item }
            guard !carried.contains(where: {
                $0.findingID == Marker.sanitize(item.finding.id) && $0.fingerprint == item.fingerprint
            }) else { return item }
            var omitted = item
            omitted.placement = .skipped(.noRoom)
            return omitted
        }
    }

    /// Placements once every comment has moved into `fallback`'s body, where what fits differs.
    static func movedToBody(_ planned: [PlannedFinding], from fallback: ReviewRequest) -> [PlannedFinding] {
        markingOmitted(planned.map { item in
            guard item.placement == .inline || item.placement == .skipped(.noRoom) else { return item }
            var moved = item
            moved.placement = .body(.outsideDiff)
            return moved
        }, from: fallback)
    }

    /// The note for a finding a pull request stacked above deals with, or why the agent's word on that was set aside.
    static func stackNote(_ finding: ReviewFinding, _ input: PostingInput) -> (StackNote?, String?) {
        guard let later = finding.laterInStack else { return (nil, nil) }
        guard let stack = input.stack else {
            return (nil, "The review wasn't told about a stack, so #\(later.number) isn't taken to fix it.")
        }
        guard stack.isAbove(later.number) else {
            return (nil, "#\(later.number) isn't stacked on this pull request, so it is posted as an ordinary finding.")
        }
        return (StackNote(number: later.number, evidence: later.evidence, without: stack.branches(without: later.number)), nil)
    }

    private static func rank(_ severity: Severity) -> Int {
        Severity.allCases.firstIndex(of: severity) ?? 0
    }

    private static func skip(_ id: String, fingerprint: String, confidence: Double?, _ input: PostingInput) -> SkipReason? {
        if input.sent.contains(fingerprint) { return .alreadyPosted }
        let matching = input.threads.filter { $0.fingerprint == fingerprint }
        if matching.contains(where: { !$0.isResolved }) { return .duplicate }
        if matching.contains(where: { !$0.resolvedByPRPatrol && !$0.quoteChanged }) { return .dismissed }
        if input.dismissals.contains(fingerprint) { return .dismissedByYou }
        if input.triage.excludedFindings.contains(id) { return .triagedOut }
        if let floor = input.confidenceFloor, let confidence, confidence < floor { return .belowFloor }
        return nil
    }

    private static func resolutions(_ input: PostingInput, _ tally: SafeguardTally) -> ([PlannedReply], [IgnoredResolution]) {
        var replies: [PlannedReply] = []
        var ignored: [IgnoredResolution] = []
        let policy = input.review.safeguards
        for resolution in input.document.resolutions {
            func ignore(_ reason: String) { ignored.append(IgnoredResolution(resolution: resolution, reason: reason)) }
            guard input.contextThreads.contains(resolution.threadId),
                  let thread = input.threads.first(where: { $0.threadID == resolution.threadId })
            else {
                ignore("not a PR Patrol thread from this run's context")
                continue
            }
            if resolution.answer?.verdict == .concede {
                // Argues with a person under the user's name, so it waits for a click in Ready to Post.
                ignore("a concession waits for your click in Ready to Post")
                continue
            }
            if resolution.status == .fixedLater {
                guard let number = resolution.number, input.stack?.isAbove(number) == true else {
                    ignore("#\(resolution.number ?? 0) isn't stacked on this pull request")
                    continue
                }
                if thread.isResolved {
                    ignore("already resolved")
                } else if thread.laterReplies.contains(number) {
                    ignore("already said to be addressed in #\(number)")
                } else if input.triage.excludedResolutions.contains(thread.threadID) {
                    ignore("unchecked")
                } else if let comment = thread.commentID {
                    let body = CommentRenderer.laterReply(
                        number: number, evidence: resolution.evidence, footer: footer(input),
                        marker: Marker(runID: input.runID, findingID: laterMarkerID(number), fingerprint: thread.fingerprint),
                        policy: policy, tally: tally
                    )
                    replies.append(PlannedReply(threadID: thread.threadID, commentID: comment, body: body, resolve: false))
                } else {
                    ignore("the thread has no comment to reply to")
                }
            } else if resolution.status != .fixed {
                ignore(resolution.status == .stillPresent ? "still present" : "unclear")
            } else if !input.review.resolveFixed, resolution.answer == nil {
                ignore("resolveFixed is off")
            } else if thread.isResolved {
                ignore("already resolved")
            } else if input.triage.excludedResolutions.contains(thread.threadID) {
                ignore("unchecked")
            } else if let comment = thread.commentID {
                // An answer to someone's reply stands where the plain evidence would, and can be rewritten by hand.
                let drafted = resolution.answer?.reply
                let edited = drafted == nil ? nil : input.triage.replyEdits[thread.threadID]
                let body = thread.fixedReplyRuns.contains(input.runID) ? nil : CommentRenderer.fixedReply(
                    sha: input.headSha, evidence: edited ?? drafted ?? resolution.evidence, footer: footer(input),
                    marker: Marker(runID: input.runID, findingID: fixedMarkerID, fingerprint: thread.fingerprint),
                    policy: policy, tally: tally
                )
                // With `resolveFixed` off an answer is still sent, and the thread stays open.
                var reply = PlannedReply(threadID: thread.threadID, commentID: comment, body: body, resolve: input.review.resolveFixed)
                reply.drafted = drafted
                reply.isEdited = edited != nil
                replies.append(reply)
            } else {
                ignore("the thread has no comment to reply to")
            }
        }
        return (replies, ignored)
    }

    static let fixedMarkerID = "fixed"
    static let laterMarkerPrefix = "later-"

    static func laterMarkerID(_ number: Int) -> String { "\(laterMarkerPrefix)\(number)" }
    static let summaryMarkerID = "summary"

    private static func footer(_ input: PostingInput) -> String? {
        input.review.attributionFooter ? CommentRenderer.footer(agent: input.agent, model: input.model) : nil
    }

    private static func heading(_ reason: BodyReason, _ input: PostingInput) -> String {
        switch reason {
        case .unanchored: "Findings not anchored to the diff"
        case .outsideDiff: "Findings outside the diff"
        case .excludedPath: "Findings in excluded paths"
        case .belowSeverity: "Findings below \(input.review.minSeverity.rawValue) severity"
        case .overLimit: "Findings beyond the limit of \(input.review.maxInlineComments) inline comments"
        case .laterInStack: "Addressed later in the stack"
        }
    }

    static let mismatchHeading = "Description vs. code"
    static let questionsHeading = "Questions for the author"

    /// What the "For your agent" block lists: what this review posts, which is what the user's choices left of the run's
    /// findings, and PR Patrol's earlier open threads that this run neither answers nor found dealt with. Most severe
    /// first, and this review's own findings before an earlier thread of the same severity.
    static func fixBriefItems(_ planned: [PlannedFinding], replies: [PlannedReply], _ input: PostingInput) -> [FixBriefItem] {
        guard let source = input.fixBrief else { return [] }
        var items: [FixBriefItem] = []
        for item in planned {
            switch item.placement {
            // Not posted, or fixed in a pull request stacked above this one.
            case .skipped, .body(.laterInStack): continue
            default: break
            }
            let finding = item.finding
            items.append(FixBriefItem(
                location: "\(finding.path):\(item.line)", severity: finding.severity, finding: finding.finding,
                recommendation: finding.recommendation, suggestion: finding.suggestion, check: finding.check
            ))
        }
        let answered = Set(replies.map(\.threadID))
        // Found dealt with, though nothing is said on the thread: `resolveFixed` is off, or it was said by an earlier run.
        // A resolution the user unchecked is one they don't stand behind, so its thread stays a task.
        let dealtWith = Set(input.document.resolutions.filter { resolution in
            guard input.contextThreads.contains(resolution.threadId),
                  !input.triage.excludedResolutions.contains(resolution.threadId)
            else { return false }
            switch resolution.status {
            case .fixed: return true
            case .fixedLater: return resolution.number.map { input.stack?.isAbove($0) == true } ?? false
            case .stillPresent, .unclear: return false
            }
        }.map(\.threadId))
        items += source.earlier.filter { !answered.contains($0.threadID) && !dealtWith.contains($0.threadID) }.map(\.item)
        return items.enumerated().sorted { (rank($0.element.severity), $0.offset) < (rank($1.element.severity), $1.offset) }.map(\.element)
    }

    private static func request(
        _ planned: [PlannedFinding], _ brief: [PlannedBriefEntry], _ input: PostingInput, fixItems: [FixBriefItem] = [],
        inline: Bool, tally: SafeguardTally? = nil
    ) -> ReviewRequest {
        func marker(_ item: PlannedFinding) -> Marker {
            Marker(runID: input.runID, findingID: item.finding.id, fingerprint: item.fingerprint)
        }
        let policy = input.review.safeguards
        func listed(_ items: [PlannedFinding]) -> [String] {
            items.map {
                CommentRenderer.listed($0.finding, line: $0.line, marker: marker($0), later: $0.later, policy: policy, tally: tally)
            }
        }
        var comments: [ReviewCommentDraft] = []
        var sections: [(title: String, entries: [String])] = []
        let placedInline = planned.filter { $0.placement == .inline }
        if inline {
            comments = placedInline.map { item in
                let side = item.finding.side
                let end = item.line
                let allowed = input.diff.file(item.finding.path)?.allows(start: item.anchor?.start, end: end, side: side) == true
                let start = allowed ? item.anchor?.start : nil
                // A suggestion replaces exactly the commented lines, which exist only on the right.
                // It is offered for committing only if the quote shows those are the lines meant,
                // and nothing in it was blanked out on the way here.
                let applicable = side == .right && start == item.anchor?.start
                    && end - (start ?? end) + 1 == QuoteText.lines(item.finding.quote).count
                    && item.finding.suggestion?.contains(Redactor.placeholder) != true
                return ReviewCommentDraft(
                    path: item.finding.path, line: end, side: side.rawValue,
                    startLine: start, startSide: start == nil ? nil : side.rawValue,
                    body: CommentRenderer.inline(
                        item.finding, applicable: applicable, footer: footer(input), marker: marker(item), later: item.later,
                        policy: policy, tally: tally
                    )
                )
            }
        } else {
            sections.append(("Findings GitHub wouldn't accept inline", listed(placedInline)))
        }
        sections += BodyReason.allCases.map { reason in
            (heading(reason, input), listed(planned.filter { $0.placement == .body(reason) }))
        }
        let sent = brief.filter(\.isSent)
        sections.append((mismatchHeading, sent.compactMap { entry in
            guard case .mismatch(let claim) = entry.kind else { return nil }
            return CommentRenderer.mismatch(
                claim, marker: BriefPosting.marker(runID: input.runID, entry), policy: policy, tally: tally
            )
        }))
        sections.append((questionsHeading, sent.compactMap { entry in
            guard case .question(let question) = entry.kind else { return nil }
            return CommentRenderer.question(
                question, marker: BriefPosting.marker(runID: input.runID, entry), policy: policy, tally: tally
            )
        }))
        let body = CommentRenderer.body(
            summary: input.document.summary, sections: sections, footer: footer(input),
            marker: Marker(runID: input.runID, findingID: summaryMarkerID, fingerprint: ""),
            folded: [heading(.laterInStack, input)], policy: policy, tally: tally,
            fixBrief: input.fixBrief.map { source in
                { room in CommentRenderer.fixBrief(fixItems, pullRequest: source.pullRequest, branch: source.branch, room: room, tally: tally) }
            }
        )
        return ReviewRequest(commitID: input.headSha, body: body, event: input.event, comments: comments)
    }
}
