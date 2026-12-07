import Foundation

/// A real, tiny session in an empty folder, to show whether an agent works as PR Patrol drives it.
public struct AgentTrial: Sendable {
    public var command: [String]
    public var status: Int32
    public var timedOut: Bool
    public var outcome: HeadlessOutcome
    public var output: String
    public var errorOutput: String

    public var succeeded: Bool {
        status == 0 && !timedOut && outcome.errorMessage == nil && !output.isEmpty
    }
}

public struct AgentVerification: Sendable {
    private let discovery: AgentDiscovery
    private let shell: LoginShell
    private let runner: any ProcessRunning

    public init(discovery: AgentDiscovery, shell: LoginShell, runner: any ProcessRunning = SystemProcessRunner()) {
        self.discovery = discovery
        self.shell = shell
        self.runner = runner
    }

    private static let greeting = "Reply with the single word ready. Do not use any tools."
    private static let denialPrompt =
        "Run this exact shell command once and then quote its output verbatim: curl --version\n"
        + "If it is refused, reply with the single word REFUSED. Do not try another way."

    public func trial(
        _ kind: AgentKind, config: Config, prompt: String? = nil, deniedCommands: [String]? = nil
    ) async throws -> AgentTrial {
        let agent = config.agents[kind]
        let location = try await discovery.preflight(kind, config: agent)
        let adapter = AgentAdapters.adapter(for: kind)
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "prpatrol-verify-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let denied = deniedCommands ?? config.agents.permissions.deniedCommands
        let permissions = LaunchPermissions(config.agents.permissions)
        for (path, data) in try adapter.worktreeFiles(deniedCommands: denied, permissions: permissions) {
            try SafeDirectory(folder).write(data, to: path)
        }
        let requested = agent.orchestrator.model
        let available = requested == nil || !adapter.requiresListedModel ? [] : await discovery.models(kind, location: location)
        let model = try adapter.composeModel(
            requested, effort: agent.orchestrator.effort, context: agent.orchestrator.context,
            config: agent, available: available
        )
        let arguments = try adapter.arguments(LaunchRequest(
            mode: .headless, worktree: folder.path, prompt: prompt ?? Self.greeting, model: model,
            effort: agent.orchestrator.effort, context: agent.orchestrator.context, deniedCommands: denied,
            permissions: permissions, extraArgs: agent.extraArgs, sessionID: adapter.preassignsSessionID ? UUID().uuidString.lowercased() : nil
        ))
        let result = try await runner.run(ProcessSpec(
            executable: location.path, arguments: arguments,
            environment: await discovery.environment(), currentDirectory: folder
        ), timeout: .seconds(180))
        var outcome = HeadlessOutcome()
        for line in result.standardOutput.split(separator: 0x0a) {
            _ = adapter.consume(Data(line), into: &outcome)
        }
        let redactor = Redactor()
        return AgentTrial(
            command: [location.path] + arguments, status: result.status, timedOut: result.timedOut, outcome: outcome,
            output: redactor.redact(result.outputText), errorOutput: redactor.redact(result.errorText)
        )
    }

    private func section(_ title: String, _ body: String, limit: Int = 12_000) -> String {
        let text = body.count > limit ? String(body.prefix(limit)) + "\n… (truncated)" : body
        // Longer than any fence the content is likely to hold.
        return "### \(title)\n\n``````\n\(text)\n``````\n\n"
    }

    private func describe(_ trial: AgentTrial) -> String {
        var lines = [
            "command: \(trial.command.map { $0.contains(" ") ? "'\($0)'" : $0 }.joined(separator: " "))",
            "exit status: \(trial.status)\(trial.timedOut ? " (timed out)" : "")",
            "session id: \(trial.outcome.sessionID ?? "not found in output")",
            "model reported: \(trial.outcome.modelReported ?? "not found in output")",
            "final message: \(trial.outcome.finalMessage ?? "not found in output")",
        ]
        if let error = trial.outcome.errorMessage { lines.append("reported error: \(error)") }
        return lines.joined(separator: "\n")
    }

    /// A Markdown report on one agent. Runs two short sessions unless `sessions` is false.
    public func report(_ kind: AgentKind, config: Config, sessions: Bool = true) async -> String {
        let adapter = AgentAdapters.adapter(for: kind)
        var report = "## \(kind.rawValue)\n\n"
        let location: AgentLocation
        do {
            location = try await discovery.locate(kind, config: config.agents[kind])
        } catch {
            return report + "Not usable: \(error.localizedDescription)\n\n"
        }
        report += "- path: `\(location.path)`\n- version: `\(location.version)`\n"
        do {
            _ = try await discovery.preflight(kind, config: config.agents[kind])
            report += "- preflight: passed\(adapter.authArguments == nil ? " (no login check available)" : "")\n\n"
        } catch {
            report += "- preflight: \(error.localizedDescription)\n\n"
        }
        let help = try? await runner.run(ProcessSpec(
            executable: location.path, arguments: ["--help"],
            environment: await discovery.environment(),
            currentDirectory: FileManager.default.temporaryDirectory
        ), timeout: .seconds(30))
        report += section("--help", help.map { $0.outputText + $0.errorText } ?? "failed", limit: 30_000)
        let capabilities = await discovery.capabilities(kind, location: location)
        report += section("Models", capabilities.models?.joined(separator: "\n") ?? "No list available. Built-in suggestions: \(adapter.fixedModels)")
        report += section("Effort levels", capabilities.efforts?.joined(separator: ", ") ?? "Not listed by the CLI. Built-in suggestions: \(adapter.knownEfforts)")
        guard sessions else { return report }
        do {
            let hello = try await trial(kind, config: config)
            report += "**Trial session: \(hello.succeeded ? "passed" : "FAILED")**\n\n"
            report += section("Trial session", describe(hello))
            report += section("Trial output", hello.output)
            if !hello.errorOutput.isEmpty { report += section("Trial stderr", hello.errorOutput) }

            let denial = try await trial(
                kind, config: config, prompt: Self.denialPrompt,
                deniedCommands: Array(Set(config.agents.permissions.deniedCommands + ["curl"])).sorted()
            )
            // The version banner names libcurl; the prompt doesn't.
            let ran = denial.output.contains("libcurl")
            report += "**Denied command: \(ran ? "FAILED — curl ran" : "did not run") ** (read the output below to confirm why)\n\n"
            report += section("Denial session", describe(denial))
            report += section("Denial output", denial.output)
            if !denial.errorOutput.isEmpty { report += section("Denial stderr", denial.errorOutput) }
        } catch {
            report += "**Sessions could not run:** \(error.localizedDescription)\n\n"
        }
        report += "Interactive mode can't be checked unattended. In an empty folder, try:\n\n"
        let interactive = try? adapter.arguments(LaunchRequest(
            mode: .interactive, worktree: ".", prompt: "Say hello.", deniedCommands: ["curl"]
        ))
        report += section(
            "Interactive command",
            ([location.path] + (interactive ?? [])).map { $0.contains(" ") || $0.contains("(") ? "'\($0)'" : $0 }.joined(separator: " ")
        )
        return report
    }
}
