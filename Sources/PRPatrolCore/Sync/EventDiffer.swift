import Foundation

public enum EventType: String, Codable, Sendable, CaseIterable {
    case newEligible, updated, threadReply, threadResolved, threadUnresolved, mentioned
    case reviewSubmitted, newFeedback, closed, merged, findingsReady, reviewFinished, reviewFailed
    /// A pull request stacked above, which a finding was posted as fixed by, closed without merging or changed the fix.
    case stackFixLost
    /// PR Patrol rebased the pull requests stacked above a branch a session pushed to. Recorded as already seen: it is
    /// something PR Patrol did, and there is nothing in it to be told about as new.
    case stackRebased
    /// Autopilot, or a sweep, posted a review on its own.
    case autopilotPosted
    /// A review autopilot or a sweep made is held in Ready to Post. The event says why.
    case autopilotHeld
}

public struct PatrolEvent: Equatable, Sendable {
    public var type: EventType
    public var actor: String?
    public var summary: String
    public var threadID: String?

    public init(_ type: EventType, actor: String? = nil, summary: String, threadID: String? = nil) {
        self.type = type
        self.actor = actor
        self.summary = summary
        self.threadID = threadID
    }
}

public enum ThreadOrigin: String, Codable, Sendable {
    case prpatrol, mine, mention, feedbackOnMyPR
}

public struct TrackedThread: Equatable, Sendable {
    public var threadID: String
    public var origin: ThreadOrigin
    public var isResolved: Bool

    public init(threadID: String, origin: ThreadOrigin, isResolved: Bool) {
        self.threadID = threadID
        self.origin = origin
        self.isResolved = isResolved
    }
}

/// Compares what a poll found against what was already known. Nothing the viewer did creates an event.
public enum EventDiffer {
    public struct Input: Sendable {
        public var detail: PullRequestDetail
        public var viewer: String
        public var isMine: Bool
        public var isEligible: Bool
        public var trackAllFeedback: Bool
        public var known: [String: TrackedThread]
        /// IDs of comments and reviews already processed.
        public var seen: Set<String>
        /// Set the first time a PR's discussion is read: only items newer than this are news.
        /// `.distantFuture` makes all of it history.
        public var baseline: Date?
        public var resolvedByPRPatrol: Set<String>

        public init(
            detail: PullRequestDetail, viewer: String, isMine: Bool, isEligible: Bool,
            trackAllFeedback: Bool = true, known: [String: TrackedThread] = [:], seen: Set<String> = [],
            baseline: Date? = nil, resolvedByPRPatrol: Set<String> = []
        ) {
            self.detail = detail
            self.viewer = viewer
            self.isMine = isMine
            self.isEligible = isEligible
            self.trackAllFeedback = trackAllFeedback
            self.known = known
            self.seen = seen
            self.baseline = baseline
            self.resolvedByPRPatrol = resolvedByPRPatrol
        }
    }

    public struct Output: Sendable {
        public var events: [PatrolEvent] = []
        public var tracked: [TrackedThread] = []
        public var seen: Set<String> = []
    }

    public static func diff(_ input: Input) -> Output {
        var output = Output()
        func isViewer(_ login: String?) -> Bool {
            login?.caseInsensitiveCompare(input.viewer) == .orderedSame
        }
        func isNews(_ id: String, _ date: Date?) -> Bool {
            if input.seen.contains(id) { return false }
            guard let baseline = input.baseline else { return true }
            return (date ?? .distantPast) > baseline
        }
        let followsAll = input.isMine && input.trackAllFeedback

        // Reviews that only carry replies are reported as the replies, not as reviews.
        var openingReviews: Set<Int> = []
        var replyingReviews: Set<Int> = []
        for thread in input.detail.threads {
            for (index, comment) in thread.comments.enumerated() {
                guard let review = comment.reviewDatabaseId else { continue }
                if index == 0 { openingReviews.insert(review) } else { replyingReviews.insert(review) }
            }
        }

        for thread in input.detail.threads {
            guard let first = thread.comments.first else { continue }
            let mentionsViewer = thread.comments.contains {
                !isViewer($0.author) && mentions(input.viewer, in: $0.body)
            }
            var origin = input.known[thread.id]?.origin
            if isViewer(first.author) {
                origin = Marker.parse(first.body) != nil ? .prpatrol : (origin ?? .mine)
            } else if origin == nil {
                if mentionsViewer, input.isEligible || followsAll {
                    origin = .mention
                } else if followsAll {
                    origin = .feedbackOnMyPR
                }
            }

            for (index, comment) in thread.comments.enumerated() {
                output.seen.insert(comment.id)
                guard !isViewer(comment.author), isNews(comment.id, comment.createdAt) else { continue }
                if mentions(input.viewer, in: comment.body), origin != nil {
                    output.events.append(.init(.mentioned, actor: comment.author, summary: excerpt(comment.body), threadID: thread.id))
                } else if index == 0, followsAll {
                    output.events.append(.init(.newFeedback, actor: comment.author, summary: excerpt(comment.body), threadID: thread.id))
                } else if origin != nil {
                    output.events.append(.init(.threadReply, actor: comment.author, summary: excerpt(comment.body), threadID: thread.id))
                }
            }

            guard let origin else { continue }
            output.tracked.append(TrackedThread(threadID: thread.id, origin: origin, isResolved: thread.isResolved))
            if let previous = input.known[thread.id], previous.isResolved != thread.isResolved {
                if thread.isResolved {
                    if !isViewer(thread.resolvedBy), !input.resolvedByPRPatrol.contains(thread.id) {
                        output.events.append(.init(.threadResolved, actor: thread.resolvedBy, summary: "Resolved: \(excerpt(first.body))", threadID: thread.id))
                    }
                } else {
                    output.events.append(.init(.threadUnresolved, summary: "Reopened: \(excerpt(first.body))", threadID: thread.id))
                }
            }
        }

        for comment in input.detail.comments {
            output.seen.insert(comment.id)
            guard !isViewer(comment.author), isNews(comment.id, comment.createdAt) else { continue }
            if mentions(input.viewer, in: comment.body), input.isEligible || followsAll {
                output.events.append(.init(.mentioned, actor: comment.author, summary: excerpt(comment.body)))
            } else if followsAll {
                output.events.append(.init(.newFeedback, actor: comment.author, summary: excerpt(comment.body)))
            }
        }

        for review in input.detail.reviews where review.state != "PENDING" {
            output.seen.insert(review.id)
            guard !isViewer(review.author), isNews(review.id, review.submittedAt) else { continue }
            let onlyReplies = review.state == "COMMENTED" && review.body.isEmpty
                && review.databaseId.map { replyingReviews.contains($0) && !openingReviews.contains($0) } == true
            if mentions(input.viewer, in: review.body), input.isEligible || followsAll {
                output.events.append(.init(.mentioned, actor: review.author, summary: excerpt(review.body)))
            } else if input.isMine, !onlyReplies {
                let verdict = switch review.state {
                case "APPROVED": "approved"
                case "CHANGES_REQUESTED": "requested changes"
                case "DISMISSED": "had a review dismissed"
                default: "reviewed"
                }
                output.events.append(.init(.reviewSubmitted, actor: review.author, summary: "\(review.author) \(verdict)"))
            }
        }
        return output
    }

    /// An @-mention of `login`, not merely of a longer name that starts with it.
    static func mentions(_ login: String, in body: String) -> Bool {
        guard !login.isEmpty else { return false }
        let pattern = "(?<![A-Za-z0-9_/@.-])@\(NSRegularExpression.escapedPattern(for: login))(?![A-Za-z0-9_/-])"
        return body.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func excerpt(_ body: String) -> String {
        let withoutComments = body.replacing(/<!--.*?-->/.dotMatchesNewlines(), with: "")
        let line = withoutComments.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        return line.count > 120 ? String(line.prefix(119)) + "…" : line
    }
}
