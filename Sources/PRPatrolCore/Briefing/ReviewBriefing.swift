import CryptoKit
import Foundation

/// An instruction file outside the repository that an agent is expected to read. Only its place and a
/// hash are kept, never what it says.
public struct ExpectedFile: Codable, Equatable, Sendable {
    public enum Scope: String, Codable, Sendable {
        case user, parentFolder, managed
    }

    public var path: String
    public var scope: Scope
    public var size: Int?
    /// Nil for a link, or a file too large to hash.
    public var sha256: String?
    public var isLink: Bool
}

/// Looks for the files from `AgentInstructionFiles` that sit outside the worktree. These are what the agent
/// is expected to read, not what it did read, and PR Patrol does not control them.
public enum ExpectedInstructionFiles {
    static let hashLimit = 2_000_000
    static let listLimit = 50

    public static func scan(agent: AgentKind, worktree: URL, home: URL) -> [ExpectedFile] {
        let sources = AgentInstructionFiles.sources(for: agent)
        var found: [ExpectedFile] = []
        var seen: Set<String> = []
        func add(_ url: URL, _ scope: ExpectedFile.Scope) {
            let path = url.standardizedFileURL.path
            guard seen.insert(path).inserted, let file = describe(path, scope) else { return }
            found.append(file)
        }

        for entry in sources.userLevel {
            let scope: ExpectedFile.Scope = entry.hasPrefix("/") ? .managed : .user
            let expanded = entry.hasPrefix("~/") ? home.appending(path: String(entry.dropFirst(2))).path : entry
            if entry.hasSuffix("/") {
                for url in markdownFiles(in: URL(filePath: expanded)) { add(url, scope) }
            } else {
                add(URL(filePath: expanded), scope)
            }
        }
        if sources.parents == .toFilesystemRoot {
            var folder = worktree.standardizedFileURL.deletingLastPathComponent()
            while folder.path != "/" {
                for name in sources.parentFiles { add(folder.appending(path: name), .parentFolder) }
                folder = folder.deletingLastPathComponent()
            }
            for name in sources.parentFiles { add(URL(filePath: "/").appending(path: name), .parentFolder) }
        }
        return found
    }

    private static func describe(_ path: String, _ scope: ExpectedFile.Scope) -> ExpectedFile? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let type = attributes[.type] as? FileAttributeType, type != .typeDirectory
        else { return nil }
        let isLink = type == .typeSymbolicLink
        let size = (attributes[.size] as? NSNumber)?.intValue
        var hash: String?
        if !isLink, let size, size <= hashLimit, let data = FileManager.default.contents(atPath: path) {
            hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        return ExpectedFile(path: path, scope: scope, size: isLink ? nil : size, sha256: hash, isLink: isLink)
    }

    /// Markdown files under a folder, by the names the caller gave and not by where links lead.
    private static func markdownFiles(in directory: URL, depth: Int = 0) -> [URL] {
        guard depth < 4, let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        var files: [URL] = []
        for name in names.sorted() where !name.hasPrefix(".") {
            let url = directory.appending(path: name)
            var isDirectory: ObjCBool = false
            let type = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
            if type == .typeSymbolicLink { continue }
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                files += markdownFiles(in: url, depth: depth + 1)
            } else if url.pathExtension.lowercased() == "md" {
                files.append(url)
            }
            if files.count >= listLimit { break }
        }
        return Array(files.prefix(listLimit))
    }
}

/// `instructions.json`: the instruction files a run was given, and what the PR did to agent configuration.
public struct InstructionsRecord: Codable, Equatable, Sendable {
    public var analysis: InstructionAnalysis
    /// Files outside the repository the agent was expected to read. Places and hashes only.
    public var expected: [ExpectedFile]
}

/// How an agent was or will be started: `launch.json`.
public struct LaunchRecord: Codable, Equatable, Sendable {
    public var agent: AgentKind
    public var mode: SessionMode
    /// The binary, or the name that will be looked for.
    public var executable: String
    /// Everything after it, exactly as the agent receives it, `extraArgs` last.
    public var arguments: [String]
    public var model: String?
    public var effort: String
    public var context: String
    public var deniedCommands: [String]
    public var extraArgs: [String]
    public var workingDirectory: String
    /// Files PR Patrol writes into the worktree for the agent, such as permission settings.
    public var worktreeFiles: [String]
}

/// What a review of a PR will be told, or was told: the prompt, how the agent starts, and the instruction
/// files it inherits. Built from the last poll's view of the PR, since the worktree is fetched afresh at the start.
public struct ReviewBriefing: Equatable, Sendable {
    public var harnessID: String
    public var harnessName: String
    public var postMode: PostMode
    public var prompt: String
    public var launch: LaunchRecord
    /// Nil when the repository hasn't been fetched far enough to tell, with the reason in `unavailable`.
    public var analysis: InstructionAnalysis?
    public var unavailable: String?
    public var expected: [ExpectedFile]
    /// The head the briefing describes.
    public var headSha: String
    public var touchesConfiguration: Bool
    /// The commit the review would be given the change since, when the pull request was reviewed before and has moved.
    public var sinceReview: String?
    /// How many replies to PR Patrol's threads the review would be asked to answer.
    public var waitingReplies = 0

    /// One line that is always visible, e.g. "Deep review + contract v1 · 4 inherited files (2 read by claude)".
    /// The settings a review uses when nothing is changed, e.g. "claude · interactive · post draft".
    public var defaults: String {
        "\(launch.agent.rawValue) · \(launch.mode.rawValue) · post \(postMode.rawValue)"
    }

    public var summary: String {
        let kind = launch.agent
        var parts = ["\(harnessName) + contract v\(PromptRenderer.contractVersion)"]
        if let analysis {
            let files = analysis.files.inherited
            let reading = files.filter { $0.isLoaded && $0.readBy.contains(kind) }.count
            let given = files.count(where: \.isLoaded)
            parts.append("\(given) inherited file\(given == 1 ? "" : "s") (\(reading) read by \(kind.rawValue))")
            let off = files.count - given - files.count(where: { $0.skipped != nil })
            if off > 0 { parts.append("\(off) switched off") }
            if !analysis.changes.isEmpty { parts.append("PR changes agent files") }
        } else {
            parts.append("instruction files not fetched yet")
        }
        if let sinceReview { parts.append("change since your review at \(String(sinceReview.prefix(7))) given") }
        if waitingReplies > 0 { parts.append("\(waitingReplies) \(waitingReplies == 1 ? "reply" : "replies") to answer") }
        return parts.joined(separator: " · ")
    }
}

public enum BriefingBuilder {
    /// What the agent will be asked and given for a PR, using what the last poll stored.
    public static func make(
        pr: PRRecord, harness: Harness, settings: ResolvedSettings, config: Config, paths: AppPaths,
        mirrors: MirrorManager, listedModels: [String] = [],
        excluding exclusions: AgentConfigSanitizer.Exclusions = .none, stack: StackContext? = nil, brief: Bool? = nil,
        waitingReplies: Int = 0, home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) async -> ReviewBriefing {
        // Written when there is an earlier review and the head has moved since; whether it can be worked out is known only
        // once the pull request is fetched.
        let since = pr.lastReviewedSha.flatMap { $0 != pr.headSha ? $0 : nil }
        let kind = settings.agent.value
        let adapter = AgentAdapters.adapter(for: kind)
        let worktree = paths.worktree(for: pr.ref)

        var analysis: InstructionAnalysis?
        var unavailable: String?
        do {
            analysis = try await mirrors.instructionAnalysis(
                for: pr.ref, baseSha: pr.baseSha, headSha: pr.headSha, excluding: exclusions
            )
        } catch {
            unavailable = "The pull request hasn't been fetched yet, so its instruction files can't be listed. (\(error.localizedDescription))"
        }

        let prompt = PromptRenderer.render(harness, .init(
            repository: pr.repo, number: pr.number, worktree: worktree.path,
            baseSha: pr.baseSha, mergeBase: analysis?.mergeBase ?? "(known once fetched)", headSha: pr.headSha,
            mode: settings.mode.value, stack: stack, brief: harness.writesBrief(chosen: brief),
            sinceReview: since != nil, answers: waitingReplies > 0
        ))
        let launch = launchRecord(
            adapter: adapter, settings: settings, config: config, worktree: worktree, sessionID: "<session id>",
            executable: nil, listedModels: listedModels, repository: config.repositories.first { RepoRef($0).key == pr.repoKey }
        )
        return ReviewBriefing(
            harnessID: harness.id, harnessName: harness.name, postMode: settings.postMode.value, prompt: prompt, launch: launch, analysis: analysis,
            unavailable: unavailable, expected: ExpectedInstructionFiles.scan(agent: kind, worktree: worktree, home: home),
            headSha: pr.headSha, touchesConfiguration: pr.diffSummary?.touchesConfiguration == true,
            sinceReview: since, waitingReplies: waitingReplies
        )
    }

    /// The launch line for resolved settings. `executable` is the found binary, once there is one.
    public static func launchRecord(
        adapter: any AgentAdapter, settings: ResolvedSettings, config: Config, worktree: URL, sessionID: String?,
        executable: String?, composedModel: String? = nil, listedModels: [String] = [], repository: RepositoryConfig? = nil
    ) -> LaunchRecord {
        let kind = adapter.kind
        let resolved = config.permissions(for: repository)
        let permissions = LaunchPermissions(resolved)
        let agentConfig = config.agents[kind]
        let model = composedModel
            ?? ((try? adapter.composeModel(
                settings.model.value, effort: settings.effort.value, context: settings.context.value, config: agentConfig,
                available: adapter.requiresListedModel ? listedModels : []
            )) ?? settings.model.value)
        let request = LaunchRequest(
            mode: settings.mode.value, worktree: worktree.path, model: model, effort: settings.effort.value,
            context: settings.context.value, deniedCommands: resolved.deniedCommands, permissions: permissions,
            extraArgs: agentConfig.extraArgs, sessionID: adapter.preassignsSessionID ? sessionID : nil,
            grok: repository?.grok ?? .init()
        )
        let files = (try? adapter.worktreeFiles(deniedCommands: resolved.deniedCommands, permissions: permissions))?.keys.sorted() ?? []
        return LaunchRecord(
            agent: kind, mode: settings.mode.value,
            executable: executable ?? (agentConfig.binary == "auto" ? (adapter.executableNames.first ?? kind.rawValue) : agentConfig.binary),
            arguments: (try? adapter.arguments(request)) ?? [], model: model, effort: settings.effort.value,
            context: settings.context.value, deniedCommands: resolved.deniedCommands, extraArgs: agentConfig.extraArgs,
            workingDirectory: worktree.path, worktreeFiles: files
        )
    }
}

extension MirrorManager {
    /// What preparing the PR's worktree would do about instructions, from the objects already in the mirror.
    public func instructionAnalysis(
        for pr: PRRef, baseSha: String, headSha: String, excluding exclusions: AgentConfigSanitizer.Exclusions = .none
    ) async throws -> InstructionAnalysis {
        try await exclusively(pr.repo) { [self] in
            try await analysis(pr, baseSha: baseSha, headSha: headSha, excluding: exclusions)
        }
    }
}
