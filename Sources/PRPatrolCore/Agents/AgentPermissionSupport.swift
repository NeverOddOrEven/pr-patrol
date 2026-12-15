import Foundation

/// What a tool is given for a permission mode and the sandbox switch, which depends on what PR Patrol has checked of
/// that tool (`docs/agent-cli-notes.md`, "`auto` permission mode and Sandbox commands"). Adapters launch with the
/// result, and Settings and Run Options say what differs from what was asked.
public struct AgentPermissions: Equatable, Sendable {
    /// The mode the tool is started in. `auto` stays only where PR Patrol has verified the tool's own.
    public var mode: PermissionMode
    /// Whether the tool's shell commands run in its sandbox.
    public var sandbox: Bool
    /// Whether that sandbox blocks the network. The contract's sandbox section says so only where it does.
    public var networkBlocked: Bool
    /// Whether the sandboxed commands' `TMPDIR` is the run's own scratch folder, which PR Patrol sets. Claude Code's
    /// sandbox sets its own, `/tmp/claude-<uid>`, shared with the user's other Claude Code sessions.
    public var ownTemp: Bool
    /// Where what was asked isn't what is applied, as sentences for Settings.
    public var notes: [String]
}

public enum AgentPermissionSupport {
    public static func name(_ agent: AgentKind) -> String {
        switch agent {
        case .claude: "Claude Code"
        case .copilot: "Copilot"
        case .cursor: "Cursor"
        case .grok: "Grok Build"
        }
    }

    /// Pure.
    /// - Parameters:
    ///   - denied: The deny rules, for the notes on those the tool can only take in another form.
    ///   - allowed: The allow rules of restricted mode, for the same.
    ///   - pushes: Whether it is for a session on the branch, which has to push.
    public static func resolve(
        _ agent: AgentKind, mode: PermissionMode, sandbox: Bool, denied: [String] = [], allowed: [String] = [], pushes: Bool = false
    ) -> AgentPermissions {
        var result = AgentPermissions(mode: mode, sandbox: false, networkBlocked: false, ownTemp: false, notes: [])
        let tool = name(agent)
        switch agent {
        case .claude:
            // `auto`, and the sandbox with the network denied, were checked on 2026-12-08 and again on 2026-12-10.
            result.sandbox = sandbox
            result.networkBlocked = sandbox
        case .copilot:
            // `auto` is its assisted approval, which a headless run has and a terminal session refuses to start with.
            // Its default sandbox policy leaves the network open and no flag changes that.
            result.sandbox = sandbox
            result.ownTemp = sandbox
            if sandbox { result.notes.append("Network not blocked: \(tool)'s sandbox protects the filesystem only.") }
            result.notes += denied.compactMap { CopilotAdapter.denyRule($0, pushes: pushes).note }
            if mode == .restricted { result.notes += allowed.compactMap { CopilotAdapter.allowRule($0).note } }
        case .cursor:
            // Its classifier alone ran a denied command and left the network open; with the sandbox on, both held.
            if mode == .auto, !sandbox {
                result.mode = .standard
                result.notes.append("\(tool)'s auto mode alone doesn't hold deny rules or block the network, so it runs as standard. Sandbox commands makes it hold.")
            }
            if sandbox {
                if mode == .auto {
                    result.sandbox = true
                    result.networkBlocked = true
                    result.ownTemp = true
                } else {
                    result.notes.append("Sandbox not available for \(tool) outside auto mode: it takes the sandbox only with it.")
                }
            }
        case .grok:
            if mode == .auto {
                result.mode = .standard
                result.notes.append("\(tool)'s auto mode hasn't been verified, so it runs as standard.")
            }
            if sandbox { result.notes.append("Sandbox not available for \(tool).") }
        }
        return result
    }
}
