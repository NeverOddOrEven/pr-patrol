import Foundation

public struct AgentLocation: Equatable, Sendable {
    public var path: String
    public var version: String
}

/// Finds agent CLIs and checks they can be used (SPEC §7.3).
public actor AgentDiscovery {
    private let shell: LoginShell
    private let runner: any ProcessRunning
    private let secrets: @Sendable () async -> Set<String>
    private var cache: [String: AgentLocation] = [:]

    public init(
        shell: LoginShell, runner: any ProcessRunning = SystemProcessRunner(),
        secrets: @escaping @Sendable () async -> Set<String> = { [] }
    ) {
        self.shell = shell
        self.runner = runner
        self.secrets = secrets
    }

    /// The environment for anything an agent CLI is run for.
    func environment() async -> [String: String] {
        AgentEnvironment.make(base: await shell.environment(), secrets: await secrets())
    }

    /// Forgets what was found, so the next lookup starts from the shell again.
    public func reset() async {
        cache = [:]
        await shell.invalidate()
    }

    private func output(_ path: String, _ arguments: [String]) async throws -> ProcessResult {
        let environment = await environment()
        return try await runner.run(
            ProcessSpec(
                executable: path, arguments: arguments, environment: environment,
                // A neutral folder, so no project configuration is picked up.
                currentDirectory: FileManager.default.temporaryDirectory
            ),
            timeout: .seconds(30)
        )
    }

    private func probe(_ kind: AgentKind, path: String, name: String) async throws -> AgentLocation {
        let adapter = AgentAdapters.adapter(for: kind)
        let result = try await output(path, adapter.versionArguments)
        guard result.succeeded else {
            throw AgentError("\(path) \(adapter.versionArguments.joined(separator: " ")) failed: \(result.errorText.prefix(300))")
        }
        let version = result.outputText.trimmingCharacters(in: .whitespacesAndNewlines)
        var about = ""
        if let arguments = adapter.aboutArguments, name == "agent" {
            about = (try? await output(path, arguments))?.outputText ?? ""
        }
        if let problem = adapter.identityProblem(name: name, version: version, about: about) {
            throw AgentError(problem)
        }
        return AgentLocation(path: path, version: String(version.prefix(200)))
    }

    public func locate(_ kind: AgentKind, config: AgentConfig) async throws -> AgentLocation {
        let adapter = AgentAdapters.adapter(for: kind)
        let key = "\(kind.rawValue) \(config.binary)"
        if let cached = cache[key], LoginShell.isExecutable(cached.path) { return cached }
        if config.binary != "auto" {
            let path = (config.binary as NSString).expandingTildeInPath
            guard LoginShell.isExecutable(path) else { throw AgentError("\(path) isn't an executable file.") }
            let location = try await probe(kind, path: path, name: URL(filePath: path).lastPathComponent)
            cache[key] = location
            return location
        }
        var rejection: (any Error)?
        for name in adapter.executableNames {
            guard let path = await shell.locate(name) else { continue }
            do {
                let location = try await probe(kind, path: path, name: name)
                cache[key] = location
                return location
            } catch {
                // Under a name it shares with another tool, a CLI that isn't this one is that tool's, and no fault.
                if name == adapter.executableNames.first { rejection = rejection ?? error }
            }
        }
        if let rejection { throw rejection }
        let name = adapter.executableNames.first ?? kind.rawValue
        throw AgentError("Couldn't find \(name). Install it, or set agents.\(kind.rawValue).binary to its full path.")
    }

    /// What was found earlier, without looking again.
    public func known(_ kind: AgentKind, config: AgentConfig) -> AgentLocation? {
        cache["\(kind.rawValue) \(config.binary)"]
    }

    /// Finds the agent and checks it is signed in.
    public func preflight(_ kind: AgentKind, config: AgentConfig) async throws -> AgentLocation {
        let location = try await locate(kind, config: config)
        let adapter = AgentAdapters.adapter(for: kind)
        if let arguments = adapter.authArguments, let result = try? await output(location.path, arguments),
           let problem = adapter.authProblem(result) {
            throw AgentError(problem)
        }
        return location
    }

    private func text(_ path: String, _ arguments: [String]) async -> String? {
        guard let result = try? await output(path, arguments), result.succeeded else { return nil }
        return result.outputText.isEmpty ? result.errorText : result.outputText
    }

    /// The models the CLI lists, or empty if it can't say.
    public func models(_ kind: AgentKind, location: AgentLocation) async -> [String] {
        let adapter = AgentAdapters.adapter(for: kind)
        guard let arguments = adapter.modelListArguments, let list = await text(location.path, arguments) else { return [] }
        return adapter.models(fromList: list)
    }

    /// What the installed CLI's own output says it accepts.
    public func capabilities(_ kind: AgentKind, location: AgentLocation) async -> AgentCapabilities {
        let adapter = AgentAdapters.adapter(for: kind)
        var found = AgentCapabilities()
        var help: String?
        if let arguments = adapter.modelListArguments, let list = await text(location.path, arguments) {
            let models = adapter.models(fromList: list)
            found.models = models.isEmpty ? nil : models
            found.modelsNote = adapter.modelListNote(list)
            if arguments == adapter.helpArguments { help = list }
        }
        if let option = adapter.effortOption {
            if help == nil { help = await text(location.path, adapter.helpArguments) }
            found.efforts = help.flatMap { HelpText.values(of: option, in: $0) }
        }
        return found
    }
}

/// The environment agent processes run in: the login shell's, without GitHub credentials.
public enum AgentEnvironment {
    /// Set by a surrounding Claude Code session, if PR Patrol was started from one.
    private static let nesting = [
        "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SESSION_ID", "CLAUDE_CODE_CHILD_SESSION",
        "CLAUDE_CODE_CHILD_NOTES_DIR", "CLAUDE_CODE_MESSAGING_SOCKET", "CLAUDE_CODE_MESSAGING_TOKEN",
        "CLAUDE_CODE_SESSION_ATTENDED", "CLAUDE_CODE_EXECPATH", "CLAUDE_PID", "CLAUDE_EFFORT", "AI_AGENT",
    ]

    /// - Parameter secrets: PR Patrol's tokens; any variable holding one is dropped, whatever its name.
    public static func make(base: [String: String], secrets: Set<String> = [], terminal: Bool = false) -> [String: String] {
        var environment = base.filter { entry in
            !LoginShell.tokenVariables.contains(entry.key)
                && !nesting.contains(entry.key)
                && !secrets.contains { !$0.isEmpty && entry.value.contains($0) }
        }
        if terminal {
            environment["TERM"] = "xterm-256color"
            environment["COLORTERM"] = "truecolor"
            if environment["LANG"] == nil, environment["LC_ALL"] == nil { environment["LANG"] = "en_US.UTF-8" }
        }
        return environment
    }
}
