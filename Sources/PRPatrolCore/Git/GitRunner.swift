import Foundation

public struct GitFailure: LocalizedError, Equatable {
    public let message: String
    public var errorDescription: String? { message }
}

public struct GitCredential: Sendable {
    public var host: String
    public var token: String

    public init(host: String, token: String) {
        // Lowercased, as `GitHubEndpoints` spells it in the URLs git is given: the helper
        // compares git's prompt with this exactly.
        self.host = host.lowercased()
        self.token = token
    }
}

/// Runs git with nothing from the user's or a repository's configuration that could execute code
/// or borrow credentials.
public struct GitRunner: Sendable {
    private let runner: any ProcessRunning
    private let executable: String
    private let baseEnvironment: [String: String]
    /// Proxy and certificate settings carried over from the global configuration.
    private let networkSettings: [String]

    public init(
        runner: any ProcessRunning = SystemProcessRunner(),
        executable: String = "/usr/bin/git",
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        networkSettings: [String] = []
    ) {
        self.runner = runner
        self.executable = executable
        self.baseEnvironment = baseEnvironment
        self.networkSettings = networkSettings
    }

    /// Reads the proxy and certificate settings that an enterprise network may depend on.
    public static func configured(shell: LoginShell, runner: any ProcessRunning = SystemProcessRunner()) async -> GitRunner {
        let environment = await shell.scrubbedEnvironment()
        let spec = ProcessSpec(
            executable: "/usr/bin/git",
            arguments: ["config", "--global", "--null", "--get-regexp", "^https?\\."],
            environment: environment
        )
        let output = (try? await runner.run(spec, timeout: .seconds(10)))?.outputText ?? ""
        return GitRunner(runner: runner, baseEnvironment: environment, networkSettings: networkSettings(from: output))
    }

    static func networkSettings(from output: String) -> [String] {
        output.split(separator: "\0").compactMap { entry in
            let parts = entry.split(separator: "\n", maxSplits: 1).map(String.init)
            guard parts.count == 2, [".proxy", ".sslcainfo", ".sslcapath"].contains(where: parts[0].lowercased().hasSuffix)
            else { return nil }
            return "\(parts[0])=\(parts[1])"
        }
    }

    private static let askPass = """
    #!/bin/sh
    case "$1" in
      "Username for 'https://$PRPATROL_GIT_HOST'"*) printf 'x-access-token\\n' ;;
      "Password for 'https://x-access-token@$PRPATROL_GIT_HOST'"*) printf '%s\\n' "$PRPATROL_GIT_TOKEN" ;;
      *) exit 1 ;;
    esac

    """

    public func run(
        _ arguments: [String],
        in directory: URL? = nil,
        credential: GitCredential? = nil,
        input: Data? = nil,
        timeout: Duration = .seconds(600)
    ) async throws -> Data {
        try await answer(arguments, in: directory, credential: credential, input: input, timeout: timeout, answers: [0]).output
    }

    /// Runs a command whose exit status is part of its answer, such as `merge-tree`, which exits 1 for conflicts.
    /// Any status outside `answers` is a failure.
    public func answer(
        _ arguments: [String],
        in directory: URL? = nil,
        credential: GitCredential? = nil,
        input: Data? = nil,
        timeout: Duration = .seconds(600),
        answers: Set<Int32>
    ) async throws -> (status: Int32, output: Data) {
        var environment = baseEnvironment.filter { !$0.key.hasPrefix("GIT_") && !LoginShell.tokenVariables.contains($0.key) }
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_LFS_SKIP_SMUDGE"] = "1"
        environment["GIT_ATTR_NOSYSTEM"] = "1"

        var settings = ["core.hooksPath=/dev/null", "core.fsmonitor=false", "core.quotePath=false", "credential.helper="]
        var helper: URL?
        if let credential {
            // A fresh file for each use, so there is no fixed script for anything else to rewrite.
            let script = FileManager.default.temporaryDirectory.appending(path: "prpatrol-askpass-\(UUID().uuidString)")
            guard FileManager.default.createFile(
                atPath: script.path, contents: Data(Self.askPass.utf8), attributes: [.posixPermissions: 0o700]
            ) else { throw GitFailure(message: "Could not create the credential helper.") }
            helper = script
            environment["GIT_ASKPASS"] = script.path
            environment["PRPATROL_GIT_HOST"] = credential.host
            environment["PRPATROL_GIT_TOKEN"] = credential.token
            settings += networkSettings
        }
        defer { if let helper { try? FileManager.default.removeItem(at: helper) } }

        let spec = ProcessSpec(
            executable: executable,
            arguments: settings.flatMap { ["-c", $0] } + arguments,
            environment: environment,
            currentDirectory: directory,
            input: input
        )
        let result = try await runner.run(spec, timeout: timeout)
        guard !result.timedOut, answers.contains(result.status) else {
            let command = arguments.first { !$0.hasPrefix("-") && !$0.hasPrefix("/") } ?? "git"
            let detail = result.timedOut ? "timed out" : result.errorText.trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitFailure(message: "git \(command) failed: \(Redactor().redact(detail))")
        }
        return (result.status, result.standardOutput)
    }

    /// Runs git as the user would, with their global configuration in force. Only for reading that configuration.
    func runUnconfined(_ arguments: [String]) async throws -> String {
        let environment = baseEnvironment.filter { !$0.key.hasPrefix("GIT_") && !LoginShell.tokenVariables.contains($0.key) }
        let result = try await runner.run(
            ProcessSpec(executable: executable, arguments: arguments, environment: environment), timeout: .seconds(10)
        )
        return result.outputText
    }

    public func text(_ arguments: [String], in directory: URL? = nil) async throws -> String {
        String(decoding: try await run(arguments, in: directory), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
