import Foundation

/// The `review` kind (SPEC §8.1): findings that would have posted on their own and didn't. Its row says why; the run
/// keeps its own status. Posting it is the journaled `PostingService.post`, the same as the Findings tab's.
public struct ReviewPosts: HeldPostKindHandler {
    public let kind = HeldPostKind.review

    private let paths: AppPaths
    private let state: StateStore
    private let config: ConfigStore
    private let posting: PostingService

    public init(paths: AppPaths, state: StateStore, config: ConfigStore, posting: PostingService) {
        self.paths = paths
        self.state = state
        self.config = config
        self.posting = posting
    }

    private func document(_ item: HeldPostRecord) async -> FindingsDocument? {
        guard let runID = item.runId, let pr = try? await state.pr(item.prKey) else { return nil }
        let artifacts = RunArtifacts(paths.runDirectory(for: pr.ref, runID: runID))
        return artifacts.findingsData.flatMap { try? FindingsParser.parse($0) }
    }

    public func rowText(_ item: HeldPostRecord) async -> String {
        guard let document = await document(item) else { return "Review" }
        func count(_ number: Int, _ one: String, _ many: String) -> String { "\(number) \(number == 1 ? one : many)" }
        if item.reason == .confidenceFloor {
            let floor = await floor(of: item)
            let below = document.findings.count { finding in floor.map { floor in finding.confidence.map { $0 < floor } ?? false } ?? false }
            return "Review: \(count(below, "finding", "findings")) below the confidence floor"
        }
        // As the post would count them: without what the Findings tab left out.
        let triage = ((try? await state.triage(runID: item.runId ?? "")) ?? nil)?.current(for: document) ?? Triage()
        let findings = document.findings.count { !triage.excludedFindings.contains($0.id) }
        let resolutions = document.resolutions.count { !triage.excludedResolutions.contains($0.threadId) }
        var parts = [count(findings, "finding", "findings")]
        if resolutions > 0 { parts.append(count(resolutions, "thread update", "thread updates")) }
        return "Review: " + parts.joined(separator: ", ")
    }

    private func floor(of item: HeldPostRecord) async -> Double? {
        guard let repoKey = try? await state.pr(item.prKey)?.repoKey else { return nil }
        return await config.current.config.autopilot(forRepositoryKey: repoKey)?.confidenceFloor
    }

    /// Exactly what a post would send: the same plan, as the preview of the Findings tab shows it.
    public func preview(_ item: HeldPostRecord) async throws -> HeldPostPreview {
        guard let runID = item.runId else { throw HeldPostError("The review is no longer known.") }
        do {
            let preview = try await posting.preview(runID: runID)
            return HeldPostPreview(
                text: preview.payload,
                headCheck: preview.headMoved ? .moved("The pull request changed after this review.") : .current,
                safeguards: preview.plan.safeguards
            )
        } catch {
            throw HeldPostError(error.localizedDescription)
        }
    }

    public func post(_ item: HeldPostRecord, allowMovedHead: Bool) async throws {
        guard let runID = item.runId, let run = try? await state.run(runID) else {
            throw HeldPostError("The review is no longer known.")
        }
        do {
            let result = try await posting.post(runID: runID, options: PostingOptions(
                allowMovedHead: allowMovedHead, sendReplies: run.postMode == .comment, stopIfNotOpen: true
            ))
            // The item stays, to send what is left.
            if result.unsentReplies > 0 { throw HeldPostError(result.warnings.joined(separator: " ")) }
        } catch let error as HeldPostError {
            throw error
        } catch PostingError.headMoved {
            throw HeldPostError("The pull request changed after this review.", moved: true)
        } catch PostingError.pendingReview {
            throw HeldPostError("You have a pending review on this pull request. Submit or delete it first.", pendingReview: true)
        } catch {
            throw HeldPostError(error.localizedDescription)
        }
    }

    /// Through the same gate and floor as the automatic post it replaces, which also keeps the row up to date.
    public func retry(_ item: HeldPostRecord) async throws -> Bool {
        guard let runID = item.runId, let run = try? await state.run(runID) else {
            throw HeldPostError("The review is no longer known.")
        }
        switch await posting.attempt(run) {
        case .held(let why): throw HeldPostError(why, pendingReview: item.reason == .pendingReview)
        case .posted(let result) where result.unsentReplies > 0: throw HeldPostError(result.warnings.joined(separator: " "))
        case .posted(let result): return result.reviewID != nil || result.replied > 0 || result.resolved > 0
        }
    }
}
