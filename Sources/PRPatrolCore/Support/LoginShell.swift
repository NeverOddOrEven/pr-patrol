import Foundation

/// GUI apps don't inherit the shell's PATH, so the environment is read from a login shell.
public actor LoginShell {
    private let runner: any ProcessRunning
    private let shell: String
    private let fallback: [String: String]
    private var cached: [String: String]?

    static let tokenVariables = ["GH_TOKEN", "GITHUB_TOKEN", "GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN"]

    public init(
        runner: any ProcessRunning = SystemProcessRunner(),
        shell: String? = nil,
        fallback: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.runner = runner
        self.shell = shell ?? fallback["SHELL"] ?? "/bin/zsh"
        self.fallback = fallback
    }

    public func environment() async -> [String: String] {
        if let cached { return cached }
        let marker = "__prpatrol_\(UUID().uuidString)__"
        let script = "/usr/bin/printf '%s' \(marker); /usr/bin/env -0; /usr/bin/printf '%s' \(marker)"
        if let output = await interactive(script),
           let body = Self.between(marker, in: output) {
            var environment: [String: String] = [:]
            for entry in body.split(separator: "\0") {
                guard let equals = entry.firstIndex(of: "=") else { continue }
                environment[String(entry[..<equals])] = String(entry[entry.index(after: equals)...])
            }
            if environment["PATH"] != nil {
                cached = environment
                return environment
            }
        }
        // Not cached, so a later call tries the shell again.
        return fallback
    }

    /// The login environment without GitHub token variables, for agents and for `gh` itself.
    public func scrubbedEnvironment() async -> [String: String] {
        var environment = await environment()
        for name in Self.tokenVariables { environment[name] = nil }
        return environment
    }

    public func invalidate() {
        cached = nil
    }

    /// The absolute path of the first candidate found on the login PATH or in the usual folders.
    public func locate(_ name: String) async -> String? {
        let marker = "__prpatrol_\(UUID().uuidString)__"
        // The name is passed as an argument, never spliced into the script.
        let script = "/usr/bin/printf '%s' \(marker); command -v -- \"$0\"; /usr/bin/printf '%s' \(marker)"
        if let output = await interactive(script, argument: name),
           let found = Self.between(marker, in: output)?.trimmingCharacters(in: .whitespacesAndNewlines),
           Self.isExecutable(found) {
            return found
        }
        let environment = await environment()
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let directories = (environment["PATH"]?.split(separator: ":").map(String.init) ?? [])
            + ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        return directories.map { "\($0)/\(name)" }.first(where: Self.isExecutable)
    }

    static func isExecutable(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return path.hasPrefix("/") && !path.contains("\n")
            && FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }

    static func between(_ marker: String, in text: String) -> String? {
        let parts = text.components(separatedBy: marker)
        return parts.count >= 3 ? parts[1] : nil
    }

    private func interactive(_ script: String, argument: String? = nil) async -> String? {
        var environment = fallback
        environment["SHELL_SESSIONS_DISABLE"] = "1"
        let spec = ProcessSpec(
            executable: shell,
            arguments: ["-lic", script] + (argument.map { [$0] } ?? []),
            environment: environment
        )
        guard let result = try? await runner.run(spec, timeout: .seconds(20)), !result.timedOut else { return nil }
        return result.outputText
    }
}
