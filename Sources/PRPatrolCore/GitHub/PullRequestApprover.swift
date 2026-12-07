import Foundation

/// Approves a pull request on GitHub by running the gh CLI, as the user: `gh pr review <number> --approve`.
public struct PullRequestApprover: Sendable {
    private let shell: LoginShell
    private let runner: any ProcessRunning
    private let tokens: any TokenProviding

    public init(shell: LoginShell, tokens: any TokenProviding, runner: any ProcessRunning = SystemProcessRunner()) {
        self.shell = shell
        self.tokens = tokens
        self.runner = runner
    }

    /// The repository is named with its host, so gh needs no checkout to tell which pull request is meant.
    static func arguments(for pr: PRRef) -> [String] {
        ["pr", "review", String(pr.number), "--approve", "--repo", "\(pr.repo.host)/\(pr.repo.owner)/\(pr.repo.name)"]
    }

    public func approve(_ pr: PRRef, host: GitHubHost) async throws {
        guard let gh = await shell.locate("gh") else {
            throw ProcessFailure(message: "The gh CLI wasn't found. Install it to approve pull requests from PR Patrol.")
        }
        // Without token variables gh acts as the identity it has stored, as it does when PR Patrol asks it for a token.
        var environment = await shell.scrubbedEnvironment()
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["NO_COLOR"] = "1"
        if host.auth == .keychainToken {
            // gh may not be signed in to a host whose token PR Patrol keeps itself. It reads one variable for
            // github.com and the other for every other host.
            let token = try await tokens.token(for: host)
            environment["GH_TOKEN"] = token
            environment["GH_ENTERPRISE_TOKEN"] = token
        }
        let result = try await runner.run(
            ProcessSpec(executable: gh, arguments: Self.arguments(for: pr), environment: environment), timeout: .seconds(60)
        )
        guard result.succeeded else {
            let said = result.errorText.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ProcessFailure(
                message: result.timedOut ? "gh didn't answer within a minute." : said.isEmpty ? "gh exited with status \(result.status)." : said
            )
        }
    }
}
