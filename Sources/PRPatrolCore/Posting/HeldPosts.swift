import Foundation
import GRDB

/// What can wait in Ready to Post.
public enum HeldPostKind: String, Codable, Sendable, CaseIterable {
    /// A proposal to split someone else's pull request into a stack (SPEC §8.5).
    case splitProposal
    /// A run's findings that would have been posted on their own and weren't (SPEC §8.1).
    case review
    /// An answer to someone's reply to one of PR Patrol's threads: a counter, or a concession (SPEC §8.3). A resolve
    /// answer isn't one: it goes with its run's resolutions.
    case reply
    /// A fix session's answer to a thread: what it did about it, and the commit (SPEC §8.3).
    case resolution
}

/// Why an item waits.
public enum HeldPostReason: String, Codable, Sendable {
    /// It always waits for the user's click, whatever the gate.
    case askFirst
    /// The repository's gate, or the global one, holds what autopilot finds.
    case gate
    /// Findings below the confidence floor, which the rest went out without.
    case confidenceFloor
    /// The branch moved while the run reviewed it.
    case headMoved
    /// The user has a pending review on the pull request, which a post must never delete or merge into.
    case pendingReview
    /// GitHub didn't take the post. `detail` holds its words.
    case postFailed
    /// No longer set, as an approval holds no post. Kept so that rows stored with it still load.
    case approvedSince
    /// Something in it may load from outside `review.imageDomains`. `detail` names what.
    case renderCheck

    public var label: String {
        switch self {
        case .askFirst: "always asks first"
        case .gate: "the gate holds automatic reviews"
        case .confidenceFloor: "below the confidence floor"
        case .headMoved: "the branch moved while it was reviewed"
        case .pendingReview: "you have a pending review on it"
        case .postFailed: "GitHub didn't take the post"
        case .approvedSince: "it was approved after the review"
        case .renderCheck: "it may load from outside review.imageDomains"
        }
    }
}

public enum HeldPostStatus: String, Codable, Sendable {
    case waiting, posted, closed, superseded
}

/// One thing waiting for the user's click before it goes to GitHub (SPEC §11, Ready to Post). The run keeps its own
/// status: this only says that something waits, and why.
public struct HeldPostRecord: Codable, Equatable, Sendable, FetchableRecord, MutablePersistableRecord, Identifiable {
    public static let databaseTableName = "heldPosts"
    public var id: Int64?
    public var prKey: String
    public var kind: HeldPostKind
    /// The run it came from, if any.
    public var runId: String?
    public var reason: HeldPostReason
    /// The head it was made against.
    public var headSha: String
    public var status: HeldPostStatus
    public var createdAt: Date
    public var settledAt: Date?
    /// GitHub's words for a failed post, or what else the user should know about why it waits.
    public var detail: String?
    /// While the row will post on its own, until when it is tried. Empty means it waits for a click.
    public var retryUntil: Date?
    /// When it was last tried on its own.
    public var lastTriedAt: Date?
    /// The thread an answer is for. Empty for the kinds that aren't about one.
    public var threadId: String?
    /// What the kind needs to post again after a restart, as JSON its handler reads.
    public var payload: String?
    /// The `payload` of a `review` row whose run counts as posted while thread replies of it are still owed.
    public static let owesReplies = "replies"
    /// The user's version of the text, when they have changed it. `payload` keeps the draft as it was first made.
    public var editedBody: String?

    public init(
        prKey: String, kind: HeldPostKind, runId: String?, reason: HeldPostReason, headSha: String, createdAt: Date,
        detail: String? = nil, retryUntil: Date? = nil, lastTriedAt: Date? = nil, threadId: String? = nil,
        payload: String? = nil, editedBody: String? = nil
    ) {
        self.prKey = prKey
        self.kind = kind
        self.runId = runId
        self.reason = reason
        self.headSha = headSha
        status = .waiting
        self.createdAt = createdAt
        self.detail = detail
        self.retryUntil = retryUntil
        self.lastTriedAt = lastTriedAt
        self.threadId = threadId
        self.payload = payload
        self.editedBody = editedBody
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    /// The reason it waits, naming what would load where that is why.
    public var label: String {
        guard reason == .renderCheck, let detail else { return reason.label }
        return "it may load from elsewhere (\(detail))"
    }

    /// For a row that will post on its own: why it hasn't yet, and that it is tried again (SPEC §11). Nil for a row that
    /// waits for a click, which says why in its reason.
    public func mark(timeZone: TimeZone = .current) -> String? {
        guard retryUntil != nil else { return nil }
        switch reason {
        case .pendingReview:
            return "Waiting for your pending review · posts once it is gone"
        case .postFailed:
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm"
            formatter.timeZone = timeZone
            let when = lastTriedAt.map { " at \(formatter.string(from: $0))" } ?? ""
            return "GitHub didn't answer\(when) · trying again after the next poll"
        default:
            return nil
        }
    }
}

/// Whether a held item still fits the pull request.
public enum HeadCheck: Equatable, Sendable {
    case current
    /// It was made for an earlier version of the pull request. Why, as a sentence.
    case moved(String)
}

/// What posting a held item would send, exactly.
public struct HeldPostPreview: Equatable, Sendable {
    public var text: String
    public var headCheck: HeadCheck
    /// What making the agent's text safe to send changed in it.
    public var safeguards = SafeguardReport()
    /// For a kind that answers someone: the thread's last comments, to read the answer against.
    public var context: String?
    /// For an editable kind: the text as the agent drafted it, and whether the user has rewritten it.
    public var drafted: String?
    public var isEdited = false
    /// False where the head check can't be overruled: a "Fixed in" whose commit isn't on the pull request's branch yet.
    public var canPostAnyway = true

    public init(
        text: String, headCheck: HeadCheck, safeguards: SafeguardReport = SafeguardReport(), context: String? = nil,
        drafted: String? = nil, isEdited: Bool = false, canPostAnyway: Bool = true
    ) {
        self.text = text
        self.headCheck = headCheck
        self.safeguards = safeguards
        self.context = context
        self.drafted = drafted
        self.isEdited = isEdited
        self.canPostAnyway = canPostAnyway
    }
}

public struct HeldPostError: LocalizedError, Equatable {
    public let message: String
    /// Set when it wasn't posted because the pull request moved; posting it anyway is the user's choice.
    public var moved = false
    /// Set when it wasn't posted because the user has a pending review on the pull request, which a post must never
    /// delete or merge into. Post All leaves it, and it goes out once that review is submitted or deleted.
    public var pendingReview = false

    public init(_ message: String, moved: Bool = false, pendingReview: Bool = false) {
        self.message = message
        self.moved = moved
        self.pendingReview = pendingReview
    }

    public var errorDescription: String? { message }
}

/// What one kind of held item supplies to Ready to Post. A new kind adds a conformance, not a new queue or view.
public protocol HeldPostKindHandler: Sendable {
    var kind: HeldPostKind { get }
    /// The row's text, such as "Split into 3 proposed".
    func rowText(_ item: HeldPostRecord) async -> String
    func preview(_ item: HeldPostRecord) async throws -> HeldPostPreview
    /// Posts it. Unless `allowMovedHead`, throws a `moved` error when its head check fails, and posts nothing.
    func post(_ item: HeldPostRecord, allowMovedHead: Bool) async throws
    /// Tries again an item that posts on its own, as the automatic post that held it would have. Throws, with the new
    /// reason kept on the item, if it still isn't posted. A kind whose items always wait for a click needn't say.
    /// - Returns: Whether anything went to GitHub: with everything left out in the Findings tab, nothing does.
    func retry(_ item: HeldPostRecord) async throws -> Bool
    /// Whether the user may rewrite the text before it posts (`HeldPosts.edit`).
    var isEditable: Bool { get }
    /// The most an edit may hold, in characters.
    var editLimit: Int { get }
    /// After a quit or crash: for an item whose post was cut short, reads GitHub, records which steps landed on the
    /// item and says so. Sends nothing. Nil when the item wasn't cut short.
    func recoverInterrupted(_ item: HeldPostRecord) async -> String?
}

extension HeldPostKindHandler {
    public func retry(_ item: HeldPostRecord) async throws -> Bool {
        try await post(item, allowMovedHead: false)
        return true
    }

    public var isEditable: Bool { false }
    public var editLimit: Int { ThreadAnswer.replyLimit }
    public func recoverInterrupted(_ item: HeldPostRecord) async -> String? { nil }
}

/// Ready to Post: what waits for the user's click, posted each through its kind.
public actor HeldPosts {
    public struct Item: Equatable, Sendable, Identifiable {
        public var record: HeldPostRecord
        public var text: String
        /// Whether the user may rewrite what it posts, and the most the rewrite may hold, in characters.
        public var isEditable = false
        public var editLimit = ThreadAnswer.replyLimit
        public var id: Int64 { record.id ?? 0 }
    }

    public struct PostAllResult: Equatable, Sendable {
        public var posted = 0
        /// Left for the user because the pull request moved, each with why.
        public var left: [String] = []
        /// Left because the user's pending review on the pull request still blocks it, each with why.
        public var blocked: [String] = []
        public var failed: [String] = []

        /// "Posted 2. Left 1: …", for a notice.
        public var summary: String {
            var parts = ["Posted \(posted)."]
            if !left.isEmpty { parts.append("Left \(left.count) for you: \(left.joined(separator: " "))") }
            if !blocked.isEmpty { parts.append("Left \(blocked.count) because you have a pending review: \(blocked.joined(separator: " "))") }
            if !failed.isEmpty { parts.append("\(failed.count) failed: \(failed.joined(separator: " "))") }
            return parts.joined(separator: " ")
        }
    }

    private let state: StateStore
    private var handlers: [HeldPostKind: any HeldPostKindHandler] = [:]
    private let now: @Sendable () -> Date
    /// Items being posted. A second Post meanwhile would send it twice.
    private var posting: Set<Int64> = []

    public init(state: StateStore, handlers: [any HeldPostKindHandler] = [], now: @escaping @Sendable () -> Date = Date.init) {
        self.state = state
        self.now = now
        for handler in handlers { self.handlers[handler.kind] = handler }
    }

    /// Every waiting item whose kind is known here, oldest first.
    public func waiting() async throws -> [Item] {
        var items: [Item] = []
        for record in try await state.heldPosts(status: .waiting) {
            guard let handler = handlers[record.kind] else { continue }
            items.append(Item(record: record, text: await handler.rowText(record), isEditable: handler.isEditable, editLimit: handler.editLimit))
        }
        return items
    }

    public func preview(id: Int64) async throws -> HeldPostPreview {
        let (record, handler) = try await find(id)
        return try await handler.preview(record)
    }

    /// Keeps the user's version of an item's text, for a kind that can be edited. The draft as first made stays in the
    /// item, so an edit that says what the draft did, or nothing, goes back to the draft.
    public func edit(id: Int64, body: String?) async throws {
        guard !posting.contains(id) else { throw HeldPostError("It is being posted.") }
        let (record, handler) = try await find(id)
        guard handler.isEditable else { throw HeldPostError("A \(record.kind.rawValue) item can't be edited.") }
        let trimmed = body?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed, trimmed.count > handler.editLimit {
            throw HeldPostError("An answer is at most \(handler.editLimit) characters; this one has \(trimmed.count).")
        }
        try await state.editHeldPost(id: id, body: trimmed?.isEmpty == false ? trimmed : nil)
    }

    /// Closes an item without posting it: the user decided against it. Nothing is sent. False when it had already settled.
    @discardableResult
    public func close(id: Int64) async throws -> Bool {
        guard !posting.contains(id) else { throw HeldPostError("It is being posted.") }
        return try await state.settleHeldPost(id: id, as: .closed, at: now())
    }

    /// After a quit or crash: finds the posts that were cut short, records what reached GitHub and says what is left for
    /// a click. Sends nothing. Each is `(item, what to tell the user)`.
    public func recoverInterrupted() async -> [(item: HeldPostRecord, note: String)] {
        var found: [(HeldPostRecord, String)] = []
        for record in (try? await state.heldPosts(status: .waiting)) ?? [] {
            guard let handler = handlers[record.kind], let note = await handler.recoverInterrupted(record) else { continue }
            found.append((record, note))
        }
        return found
    }
    public func post(id: Int64, allowMovedHead: Bool = false) async throws {
        guard posting.insert(id).inserted else { throw HeldPostError("It is already being posted.") }
        defer { posting.remove(id) }
        let (record, handler) = try await find(id)
        try await handler.post(record, allowMovedHead: allowMovedHead)
        // A review ending meanwhile may have superseded it; a later one then knows it was posted.
        try await state.markHeldPostPosted(id: id, at: now())
    }

    /// Tries again an item that posts on its own. Not a click: it never posts past a moved head.
    /// - Returns: Whether anything went to GitHub.
    @discardableResult
    public func retry(id: Int64) async throws -> Bool {
        guard posting.insert(id).inserted else { throw HeldPostError("It is already being posted.") }
        defer { posting.remove(id) }
        let (record, handler) = try await find(id)
        let sent = try await handler.retry(record)
        try await state.markHeldPostPosted(id: id, at: now())
        return sent
    }

    /// Posts each waiting item whose head check passes, and leaves the others for the user.
    public func postAll() async -> PostAllResult {
        var result = PostAllResult()
        for item in (try? await waiting()) ?? [] {
            do {
                try await post(id: item.id)
                result.posted += 1
            } catch let error as HeldPostError where error.moved {
                result.left.append("\(item.text) (\(error.message))")
            } catch let error as HeldPostError where error.pendingReview {
                result.blocked.append("\(item.text)")
            } catch {
                result.failed.append("\(item.text): \(error.localizedDescription)")
            }
        }
        return result
    }

    private func find(_ id: Int64) async throws -> (HeldPostRecord, any HeldPostKindHandler) {
        guard let record = try await state.heldPost(id: id), record.status == .waiting else {
            throw HeldPostError("That item no longer waits to be posted.")
        }
        guard let handler = handlers[record.kind] else { throw HeldPostError("PR Patrol can't post a \(record.kind.rawValue) item.") }
        return (record, handler)
    }
}
