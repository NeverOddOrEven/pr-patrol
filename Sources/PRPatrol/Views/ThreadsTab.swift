import PRPatrolCore
import SwiftUI

/// The pull request's tracked discussion, laid out to be read: each review thread a card holding its posts, with the
/// replies under the first, then the reviews and conversation comments that count.
struct ThreadsTab: View {
    @Environment(AppModel.self) private var model
    let overview: PROverview
    @State private var replying: ReplyTarget?
    /// Threads opened or closed by hand. Left alone, an open thread shows its posts and a resolved one doesn't.
    @State private var toggled: Set<String> = []

    private struct ReplyTarget: Identifiable {
        var threadID: String
        var id: String { threadID }
    }

    var body: some View {
        let pr = overview.pr
        let tracked = Dictionary(overview.trackedThreads.map { ($0.threadId, $0) }, uniquingKeysWith: { first, _ in first })
        let threads = (pr.detail?.threads ?? []).filter { tracked[$0.id] != nil }
        let reviews = pr.isMine ? (pr.detail?.reviews ?? []).filter { shows($0) } : []
        let viewer = model.repoRecords.first { $0.key == pr.repoKey }?.viewerLogin ?? ""
        // On my own PRs the whole conversation counts; elsewhere, only where I'm mentioned.
        let conversation = (pr.detail?.comments ?? []).filter {
            pr.isMine || !viewer.isEmpty && $0.body.localizedCaseInsensitiveContains("@\(viewer)")
        }
        VStack(spacing: 0) {
            if FeedbackContext.openFeedback(in: pr.detail) > 0, pr.state == .open {
                HStack {
                    Text("Every unresolved thread and review comment can be fixed in one session.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    FixFeedbackButton(pr: pr)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                Divider()
            }
            ScrollViewReader { proxy in
                ScrollView {
                    // Not lazy: a lazy stack measures a long comment, such as a review's table of files, differently
                    // each time it comes back into view from above, and scrolling up can then loop without end.
                    VStack(alignment: .leading, spacing: 12) {
                        if !threads.isEmpty {
                            let open = threads.count { !$0.isResolved }
                            heading("Review threads", note: "\(open) open · \(threads.count - open) resolved")
                            ForEach(threads) { thread in
                                card(thread, origin: tracked[thread.id]?.origin, viewer: viewer).id(thread.id)
                            }
                        }
                        if !reviews.isEmpty {
                            heading("Reviews", note: nil)
                            ForEach(reviews) { review in
                                single(
                                    review.author, body: review.body, date: review.submittedAt, url: review.url,
                                    state: review.state, viewer: viewer
                                )
                            }
                        }
                        if !conversation.isEmpty {
                            heading("Conversation", note: nil)
                            ForEach(conversation) { comment in
                                single(
                                    comment.author, body: comment.body, date: comment.createdAt, url: comment.url,
                                    state: nil, viewer: viewer
                                )
                            }
                        }
                    }
                    // Wide enough for code, narrow enough that a line of prose can be followed back to its start.
                    .frame(maxWidth: 820, alignment: .leading)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .overlay {
                    if threads.isEmpty, reviews.isEmpty, conversation.isEmpty {
                        ContentUnavailableView("No tracked threads", systemImage: "bubble.left.and.bubble.right")
                    }
                }
                .onAppear { scroll(proxy) }
                .onChange(of: model.focusedThread) { scroll(proxy) }
            }
        }
        .sheet(item: $replying) { target in
            if let thread = overview.pr.detail?.threads.first(where: { $0.id == target.threadID }) {
                ReplySheet(prKey: overview.id, thread: thread)
            }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        guard let id = model.focusedThread else { return }
        withAnimation { proxy.scrollTo(id, anchor: .center) }
    }

    private func shows(_ review: SubmittedReview) -> Bool {
        review.state != "PENDING" && (!review.body.isEmpty || review.state != "COMMENTED")
    }

    private func isExpanded(_ thread: ReviewThread) -> Bool {
        model.focusedThread == thread.id || thread.isResolved == toggled.contains(thread.id)
    }

    private func heading(_ title: String, note: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.headline)
            if let note { Text(note).font(.subheadline).foregroundStyle(.secondary) }
        }
        .padding(.top, 6)
    }

    // MARK: A review thread

    private func card(_ thread: ReviewThread, origin threadOrigin: ThreadOrigin?, viewer: String) -> some View {
        let expanded = isExpanded(thread)
        let focused = model.focusedThread == thread.id
        let host = overview.pr.host
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                Text("\(thread.path)\(thread.line.map { ":\($0)" } ?? "")")
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(thread.path)
                if !origin(threadOrigin).isEmpty { Tag(origin(threadOrigin)) }
                if thread.isOutdated {
                    Tag("outdated").help("The code this thread was left on has changed since.")
                }
                Spacer(minLength: 12)
                ThreadStateBadge(
                    isResolved: thread.isResolved, resolvedBy: thread.resolvedBy.map { model.displayName($0, host: host) }
                )
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.quaternary.opacity(0.35))
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.15)) {
                    if focused {
                        // Focus alone keeps a thread open, so folding it away takes dropping the focus as well.
                        model.focusedThread = nil
                        if thread.isResolved { toggled.remove(thread.id) } else { toggled.insert(thread.id) }
                    } else {
                        toggled.formSymmetricDifference([thread.id])
                    }
                }
            }
            .help(expanded ? "Click to fold this thread away." : "Click to read this thread.")
            Divider()
            if expanded {
                VStack(alignment: .leading, spacing: 14) {
                    if let first = thread.comments.first {
                        Post(comment: first, host: host, viewer: viewer, prAuthor: overview.pr.author, small: false)
                    }
                    let replies = Array(thread.comments.dropFirst())
                    if !replies.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(replies) { reply in
                                Post(comment: reply, host: host, viewer: viewer, prAuthor: overview.pr.author, small: true)
                            }
                        }
                        .padding(.leading, 14)
                        .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 2) }
                        // Under the first post's text, past its picture.
                        .padding(.leading, PostMetrics.pictureSize / 2 - 1)
                    }
                    // What PR Patrol has ready to say here, not said until the user posts it.
                    ForEach(model.heldItems.filter { $0.record.prKey == overview.id && $0.record.threadId == thread.id }) { item in
                        HeldAnswer(item: item)
                    }
                }
                .padding(12)
                Divider()
                HStack(spacing: 14) {
                    if model.resolvingThreads.contains(thread.id) {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text("Resolving on GitHub…").foregroundStyle(.secondary)
                        }
                    } else if !thread.isResolved, overview.pr.state == .open, thread.comments.first?.databaseId != nil {
                        Button("Reply…", systemImage: "arrowshape.turn.up.left") { replying = ReplyTarget(threadID: thread.id) }
                        Button("Resolve", systemImage: "checkmark.circle") { model.resolveThread(prKey: overview.id, threadID: thread.id) }
                            .help("Resolve this thread on GitHub. Others on the pull request see it as resolved straight away.")
                    }
                    Spacer()
                    Button("Open on GitHub", systemImage: "safari") {
                        model.openWeb(thread.comments.last?.url ?? overview.pr.url)
                    }
                }
                .buttonStyle(.link)
                .font(.callout)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
            } else {
                HStack(spacing: 6) {
                    if let first = thread.comments.first {
                        Text(model.displayName(first.author, host: host)).fontWeight(.medium)
                        Text(PostMetrics.firstLine(of: first.body)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 12)
                    Text(thread.comments.count == 1 ? "1 post" : "\(thread.comments.count) posts").foregroundStyle(.secondary)
                }
                .font(.callout)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
        .cardStyle(edge: focused ? Color.accentColor : thread.isResolved ? Color.green.opacity(0.45) : nil, heavy: focused)
    }

    private func origin(_ origin: ThreadOrigin?) -> String {
        switch origin {
        case .prpatrol: "PR Patrol"
        case .mine: "mine"
        case .mention: "mention"
        case .feedbackOnMyPR: "feedback"
        case nil: ""
        }
    }

    // MARK: A review or a conversation comment

    private func single(_ author: String, body: String, date: Date?, url: String, state: String?, viewer: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Post(
                author: author, text: body, date: date, host: overview.pr.host, viewer: viewer, prAuthor: overview.pr.author,
                small: false
            ) {
                if let state { ReviewStateBadge(state: state) }
                Button("Open on GitHub", systemImage: "safari") { model.openWeb(url) }
                    .buttonStyle(.link)
                    .labelStyle(.iconOnly)
                    .help("Open on GitHub.")
            }
            .padding(12)
        }
        .cardStyle(edge: nil, heavy: false)
    }
}

/// An answer waiting for the user's click, under the thread's last comment: greyed, because it isn't posted.
private struct HeldAnswer: View {
    @Environment(AppModel.self) private var model
    let item: HeldPosts.Item

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "text.bubble").foregroundStyle(.secondary)
                Text(item.text).font(.callout.weight(.medium))
                Tag("not posted")
                    .help("This is waiting for you. Nothing here has been sent to GitHub, apart from what is said below.")
            }
            if let answer = item.record.answerText {
                Text(answer).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let evidence = item.record.answerEvidence {
                Text("The run's evidence: \(evidence)").font(.caption).foregroundStyle(.tertiary).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            // A post that was cut short says which steps landed, such as "Replied; not resolved yet".
            if let progress = item.record.detail {
                Label(progress, systemImage: "arrow.clockwise").font(.caption).foregroundStyle(.orange)
            }
            HStack(spacing: 14) {
                if item.isEditable { Button("Edit…") { model.previewHeld(item, editing: true) } }
                Button(item.record.detail == nil ? "Post…" : "Finish…") { model.previewHeld(item) }
                Button("Close") { model.closeHeld(item) }
                    .help("Don't post it. Nothing is sent.")
            }
            .buttonStyle(.link)
            .font(.callout)
        }
        .padding(10)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    }
}

/// Whether a thread is settled, for the top right corner of its card.
private struct ThreadStateBadge: View {
    @Environment(\.colorScheme) private var colorScheme
    let isResolved: Bool
    let resolvedBy: String?

    var body: some View {
        if isResolved {
            Label("Resolved", systemImage: "checkmark.circle.fill")
                .font(.caption.weight(.semibold))
                // The system's green is too pale to read as text on a light background.
                .foregroundStyle(colorScheme == .dark ? Color.green : Color.green.mix(with: .black, by: 0.3))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.green.opacity(0.18), in: Capsule())
                .help(resolvedBy.map { "Resolved by \($0)." } ?? "This thread is resolved.")
        } else {
            Label("Open", systemImage: "circle")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.quaternary.opacity(0.6), in: Capsule())
                .help("This thread isn't resolved.")
        }
    }
}

/// What a submitted review came to.
private struct ReviewStateBadge: View {
    let state: String

    var body: some View {
        let (symbol, tint): (String, Color) = switch state {
        case "APPROVED": ("checkmark.circle.fill", .green)
        case "CHANGES_REQUESTED": ("exclamationmark.circle.fill", .red)
        case "DISMISSED": ("minus.circle", .secondary)
        default: ("text.bubble", .secondary)
        }
        Label(state.lowercased().replacingOccurrences(of: "_", with: " ").localizedCapitalized, systemImage: symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(0.14), in: Capsule())
    }
}

/// One person's post: who and when, then what they wrote, rendered as Markdown.
private struct Post<Trailing: View>: View {
    @Environment(AppModel.self) private var model
    let author: String
    let text: String
    let date: Date?
    let host: String
    let viewer: String
    let prAuthor: String
    /// A reply, drawn a size down.
    let small: Bool
    @ViewBuilder var trailing: Trailing

    var body: some View {
        let name = model.displayName(author, host: host)
        let isViewer = !viewer.isEmpty && author.caseInsensitiveCompare(viewer) == .orderedSame
        HStack(alignment: .top, spacing: 10) {
            Picture(name: name, login: author, size: small ? 22 : PostMetrics.pictureSize)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(name).font(small ? .callout.weight(.semibold) : .body.weight(.semibold)).help("@\(author)")
                    if isViewer {
                        Tag("you")
                    } else if author.caseInsensitiveCompare(prAuthor) == .orderedSame {
                        Tag("author").help("Wrote the pull request.")
                    }
                    // A date GitHub didn't give is stored as the distant past.
                    if let date, date > Date(timeIntervalSince1970: 0) {
                        Text(date.formatted(.relative(presentation: .named)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help(date.formatted(date: .long, time: .shortened))
                    }
                    Spacer(minLength: 8)
                    trailing
                }
                let source = PostMetrics.readable(text)
                if source.isEmpty {
                    Text("No comment.").font(.callout).foregroundStyle(.tertiary)
                } else {
                    MarkdownView(source: source)
                }
            }
        }
    }
}

extension Post where Trailing == EmptyView {
    init(comment: ThreadComment, host: String, viewer: String, prAuthor: String, small: Bool) {
        self.init(
            author: comment.author, text: comment.body, date: comment.createdAt, host: host, viewer: viewer,
            prAuthor: prAuthor, small: small
        ) { EmptyView() }
    }
}

private enum PostMetrics {
    static let pictureSize: CGFloat = 28

    /// The body without what GitHub wouldn't show as text: PR Patrol's hidden markers, and the tags it sets small print in.
    static func readable(_ body: String) -> String {
        cleaned.value(for: body) { body in
            body.replacing(/<!--.*?-->/.dotMatchesNewlines(), with: "")
                .replacing(/<\/?sub>/, with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private static let cleaned = Memo<String>()

    /// The first line with anything on it, as plain text, for a thread that is folded away.
    static func firstLine(of body: String) -> String {
        let line = readable(body).split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) } ?? ""
        return String(line).replacing(/\*\*([^*\n]+)\*\*/) { $0.output.1 }
            .replacing(/^[#>\s]+/, with: "")
            .replacing("`", with: "")
    }
}

/// Stands in for a profile picture, which isn't loaded: the person's initials on a colour of their own.
private struct Picture: View {
    let name: String
    let login: String
    let size: CGFloat

    /// Without green and red, which say resolved and changes requested here.
    private static let colors: [Color] = [.blue, .purple, .pink, .orange, .teal, .indigo, .brown, .cyan]

    var body: some View {
        // Summed, not hashed: `hashValue` differs from launch to launch, and a person's colour shouldn't.
        let color = Self.colors[login.lowercased().unicodeScalars.reduce(0) { ($0 + Int($1.value)) % Self.colors.count }]
        Circle()
            .fill(color.gradient)
            .frame(width: size, height: size)
            .overlay {
                Text(initials).font(.system(size: size * 0.4, weight: .semibold, design: .rounded)).foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }

    private var initials: String {
        let words = name.split { !$0.isLetter && !$0.isNumber }
        let letters = words.count > 1 ? [words.first, words.last].compactMap { $0?.first } : Array((words.first ?? "?").prefix(2))
        return String(letters).uppercased()
    }
}

private extension View {
    /// A card on the window's background. `edge` colours its border, and `heavy` thickens it.
    func cardStyle(edge: Color?, heavy: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        return background(Color(nsColor: .controlBackgroundColor))
            .clipShape(shape)
            .overlay(shape.strokeBorder(edge ?? Color(nsColor: .separatorColor), lineWidth: heavy ? 2 : 1))
    }
}

/// Writing a reply takes two steps: type it, then read exactly what will be sent and send it.
private struct ReplySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let prKey: String
    let thread: ReviewThread
    @State private var text = ""
    @State private var prepared: PostingService.ThreadReplyPreview?
    @State private var problem: String?
    @State private var sending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // The thread is someone's text, shown as plain text and nothing more.
            if let first = thread.comments.first {
                let host = model.overviews.first { $0.id == prKey }?.pr.host ?? ""
                Text("\(model.displayName(first.author, host: host)) wrote:").font(.caption.bold())
                ScrollView { Text(first.body).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 110)
                    .padding(6)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
            }
            if let prepared {
                Text("This is exactly what will be posted to the thread, as you:").font(.headline)
                ScrollView { Text(prepared.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(minHeight: 80, maxHeight: 180)
                    .padding(6)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
            } else {
                Text("Your reply").font(.headline)
                TextEditor(text: $text).font(.body).frame(minHeight: 100)
            }
            if let problem { Text(problem).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                if prepared != nil {
                    if sending { ProgressView().controlSize(.small) }
                    Button("Edit") { prepared = nil }
                        .disabled(sending)
                    Button("Send Reply") { send() }
                        .buttonStyle(.borderedProminent)
                        .disabled(sending)
                } else {
                    Button("Review Reply") { prepare() }
                        .buttonStyle(.borderedProminent)
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding()
        .frame(width: 520)
    }

    private func prepare() {
        Task {
            do {
                prepared = try await model.previewReply(prKey: prKey, threadID: thread.id, text: text)
                problem = nil
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func send() {
        guard let prepared else { return }
        sending = true
        Task {
            do {
                try await model.sendReply(prepared)
                dismiss()
            } catch {
                problem = "Couldn't send the reply: \(error.localizedDescription)"
                sending = false
            }
        }
    }
}
