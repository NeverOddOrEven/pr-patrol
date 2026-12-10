import Foundation

/// Which of PR Patrol's threads have a reply waiting for an answer, and how many rounds each has had (SPEC §8.3).
/// Pure: the context files, follow-up candidates and Your Move all read the same answers from it.
public enum ThreadRounds {
    /// Rounds on one thread before PR Patrol stops drafting answers to it.
    public static let defaultLimit = 2

    /// What a thread's comments say about answering it.
    public struct Standing: Equatable, Sendable {
        /// Rounds so far. PR Patrol posts as the user, so its answers close rounds too.
        public var rounds: Int
        /// The newest comment by someone other than the user, when it is the last of the thread (bots aside).
        public var reply: ThreadComment?
        /// A reply waits for an answer: it is newer than anything a run was asked to answer, and the thread is under
        /// the limit.
        public var waiting: Bool
        /// The person's reply is the last word, and the thread has had its rounds, so PR Patrol drafts nothing and the
        /// row says so.
        public var talkToAuthor: Bool
    }

    /// Rounds a thread has had: each run of comments by others that the user's comment follows is one, so an author
    /// who answers in three comments in a row and is then answered has had one. A bot's comments aren't counted.
    public static func count(_ comments: [ThreadComment], viewer: String) -> Int {
        var rounds = 0
        var othersSpoke = false
        for comment in comments where !comment.isBot {
            if isViewer(comment.author, viewer) {
                if othersSpoke { rounds += 1 }
                othersSpoke = false
            } else {
                othersSpoke = true
            }
        }
        return rounds
    }

    /// Whether `rounds` is at the limit.
    public static func atLimit(_ rounds: Int, limit: Int) -> Bool { rounds >= limit }

    /// - Parameters:
    ///   - answeredUpTo: The comment a run of the pull request was last asked to answer, if any (`answeredUpTo`).
    ///   - limit: Rounds before drafting stops.
    public static func standing(
        of comments: [ThreadComment], viewer: String, answeredUpTo: String?, limit: Int
    ) -> Standing {
        let rounds = count(comments, viewer: viewer)
        // Bots' comments neither start an answer nor hide the person's reply they follow.
        let person = comments.indices.last { !comments[$0].isBot }
        guard let index = person, !isViewer(comments[index].author, viewer) else {
            return Standing(rounds: rounds, reply: nil, waiting: false, talkToAuthor: false)
        }
        let reply = comments[index]
        let answered = answeredUpTo.flatMap { id in comments.firstIndex { $0.id == id } } ?? -1
        // At the limit the row says "Talk to the author" whatever a run was asked, until the user replies by hand.
        let stopped = atLimit(rounds, limit: limit)
        return Standing(rounds: rounds, reply: reply, waiting: !stopped && index > answered, talkToAuthor: stopped)
    }

    /// The newest comment of each thread that a run which didn't end `interrupted` was asked to answer. A run a quit or
    /// crash cut short isn't an attempt, so its record counts for nothing; a failed, cancelled or empty one does, so the
    /// same reply isn't tried again. "Newest" is by place in the thread, since GraphQL ids don't order, and a recorded
    /// comment that is no longer in the thread counts for nothing.
    public static func answeredUpTo(runs: [RunRecord], threads: [ReviewThread]) -> [String: String] {
        var asked: [String: Set<String>] = [:]
        for run in runs where run.status != .interrupted {
            for (thread, comment) in run.repliesAsked ?? [:] { asked[thread, default: []].insert(comment) }
        }
        var result: [String: String] = [:]
        for thread in threads {
            guard let ids = asked[thread.id] else { continue }
            if let newest = thread.comments.last(where: { ids.contains($0.id) }) { result[thread.id] = newest.id }
        }
        return result
    }

    static func isViewer(_ login: String, _ viewer: String) -> Bool {
        login.caseInsensitiveCompare(viewer) == .orderedSame
    }
}
