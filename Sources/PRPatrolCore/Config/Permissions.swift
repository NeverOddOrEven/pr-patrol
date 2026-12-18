import Foundation

/// What an automatic review may do (SPEC §11).
public enum Permissions {
    public struct Automatic: Equatable, Sendable {
        /// Which layer of the settings a mode came from.
        public enum Layer: Equatable, Sendable {
            case repository, global
        }

        /// The permissions the review runs with: the repository's and the global lists, the tighter of the two modes, and
        /// the sandbox on if either layer has it on.
        public var config: PermissionsConfig
        /// The mode autopilot's own layer asked for.
        public var asked: PermissionMode
        /// The mode a review of the repository the user starts has.
        public var manual: PermissionMode
        /// Whether autopilot's own layer turned Sandbox commands on.
        public var askedSandbox = false
        /// Where autopilot's mode came from.
        public var askedFrom = Layer.global
        /// Where the mode of a review the user starts came from.
        public var manualFrom = Layer.global

        /// Whether the user's own mode held autopilot's back.
        public var capped: Bool { asked.looseness > manual.looseness }

        /// "restricted, the repository's; autopilot asked for auto", for Settings and Run Options, when the cap applied.
        public var note: String? {
            guard capped else { return nil }
            let source = manualFrom == .repository ? "the repository's" : "the global one"
            return "\(manual.phrase), \(source); autopilot asked for \(asked.phrase)"
        }

        /// What an automatic review runs with, and where that came from, as sentences for Settings and Run Options.
        public var lines: [String] {
            var lines = ["Automatic reviews run in \(config.mode.phrase) mode, with Sandbox commands \(config.sandbox ? "on" : "off")."]
            if let note {
                lines.append("Held back: \(note).")
            } else {
                lines.append(askedFrom == .repository
                    ? "The mode is this repository's autopilot setting."
                    : "The mode is autopilot's own setting, in Settings → General.")
            }
            if config.sandbox, !askedSandbox {
                lines.append("Sandbox commands is on because a review you start has it on.")
            }
            return lines
        }

        /// What a tool does with them: where it can't take the mode or the sandbox, the notes say so. Not the notes on
        /// command rules, which are the same for every review and are in Settings → Tools.
        public func support(for agent: AgentKind) -> AgentPermissions {
            AgentPermissionSupport.resolve(agent, mode: config.mode, sandbox: config.sandbox)
        }
    }

    /// An automatic review never runs with looser permissions than a review of the same repository the user starts. Its
    /// mode is the tighter of its own and that one, ordered restricted, auto, standard, allow all, and Sandbox commands is
    /// on if either has it on. Every list stays the manual one's. Pure.
    ///
    /// - Parameters:
    ///   - manual: What a review the user starts resolves to for the repository: its permissions over the global ones.
    ///   - autopilot: The layer for automatic reviews, repository over global.
    public static func forAutomaticReview(manual: PermissionsConfig, autopilot: AutopilotPermissions) -> Automatic {
        var config = manual
        config.mode = autopilot.mode.looseness < manual.mode.looseness ? autopilot.mode : manual.mode
        config.sandbox = manual.sandbox || autopilot.sandbox
        return Automatic(config: config, asked: autopilot.mode, manual: manual.mode, askedSandbox: autopilot.sandbox)
    }
}
