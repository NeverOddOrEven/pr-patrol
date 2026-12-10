import Foundation

/// What an automatic review may do (SPEC §11).
public enum Permissions {
    public struct Automatic: Equatable, Sendable {
        /// The permissions the review runs with: the repository's and the global lists, the tighter of the two modes, and
        /// the sandbox on if either layer has it on.
        public var config: PermissionsConfig
        /// The mode autopilot's own layer asked for.
        public var asked: PermissionMode
        /// The mode a review of the repository the user starts has.
        public var manual: PermissionMode

        /// Whether the user's own mode held autopilot's back.
        public var capped: Bool { asked.looseness > manual.looseness }

        /// "restricted, the repository's; autopilot asked for auto", for Settings and Run Options, when the cap applied.
        public var note: String? {
            capped ? "\(manual.rawValue), the one a review you start has; autopilot asked for \(asked.rawValue)" : nil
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
        return Automatic(config: config, asked: autopilot.mode, manual: manual.mode)
    }
}
