import Foundation

public enum ConfigValidator {
    public static func problems(in config: Config) -> [String] {
        var problems: [String] = []
        func require(_ condition: Bool, _ message: @autoclosure () -> String) {
            if !condition { problems.append(message()) }
        }
        // Commands and sites end up inside a rule such as `Bash(…)`, and Grok Build splits rules on commas.
        func checkPermissions(_ permissions: PermissionsOverride, label: String) {
            for directory in permissions.directories ?? [] {
                require(
                    directory.hasPrefix("/") || directory.hasPrefix("~/"),
                    "\(label).directories: \"\(directory)\" must be an absolute or ~/ path."
                )
            }
            for url in permissions.urls ?? [] {
                require(
                    !url.isEmpty && !url.contains(where: { $0.isWhitespace || ",()".contains($0) }),
                    "\(label).urls: \"\(url)\" isn't a site name or address."
                )
            }
            for (key, commands) in [("allowedCommands", permissions.allowedCommands), ("deniedCommands", permissions.deniedCommands)] {
                guard let commands else { continue }
                require(
                    commands.allSatisfy { !$0.trimmingCharacters(in: .whitespaces).isEmpty },
                    "\(label).\(key) can't contain empty entries."
                )
                for command in commands where command.contains(where: { ",()".contains($0) || $0.isNewline }) {
                    require(false, "\(label).\(key): \"\(command)\" can't contain commas, parentheses or line breaks.")
                }
            }
        }

        require(config.pollIntervalMinutes >= 1, "pollIntervalMinutes must be at least 1.")
        require(config.review.maxConcurrent >= 1, "review.maxConcurrent must be at least 1.")
        require(config.review.maxInlineComments >= 0, "review.maxInlineComments can't be negative.")
        require(isHarnessID(config.review.defaultHarness), "review.defaultHarness: \"\(config.review.defaultHarness)\" isn't a valid harness id.")
        require(config.review.talkToAuthorAfter >= 1, "review.talkToAuthorAfter must be at least 1.")
        for domain in config.review.imageDomains {
            require(
                isHostName(domain) && !domain.contains(":"),
                "review.imageDomains: \"\(domain)\" must be a bare domain name, such as example.com."
            )
        }
        require(config.storage.runRetentionDays >= 0, "storage.runRetentionDays can't be negative.")
        require(
            config.autopilot.replySettleMinutes.isFinite && config.autopilot.replySettleMinutes >= 0,
            "autopilot.replySettleMinutes must be a number of minutes, zero or more."
        )
        require(
            config.autopilot.settleHours.isFinite && config.autopilot.settleHours >= 0,
            "autopilot.settleHours must be a number of hours, zero or more."
        )
        require((config.autopilot.dailyLimit ?? 1) >= 1, "autopilot.dailyLimit must be at least 1, or left out for no limit.")
        require(
            config.autopilot.confidenceFloor.map { (0...1).contains($0) } ?? true,
            "autopilot.confidenceFloor must be between 0 and 1, or left out."
        )

        for kind in AgentKind.allCases {
            let agent = config.agents[kind]
            require(agent.timeoutMinutes >= 1, "agents.\(kind.rawValue).timeoutMinutes must be at least 1.")
            require(
                agent.binary == "auto" || agent.binary.hasPrefix("/") || agent.binary.hasPrefix("~/"),
                "agents.\(kind.rawValue).binary must be \"auto\" or a full path."
            )
            let values = [agent.orchestrator.model, agent.orchestrator.effort, agent.orchestrator.context]
                .compactMap { $0 } + agent.modelSlugs.map(\.slug) + agent.modelEfforts.flatMap(\.efforts)
            require(
                !values.contains { $0.hasPrefix("-") },
                "agents.\(kind.rawValue): models, efforts and contexts can't start with a hyphen."
            )
            require(
                agent.modelEfforts.allSatisfy { !$0.model.trimmingCharacters(in: .whitespaces).isEmpty },
                "agents.\(kind.rawValue).modelEfforts: each entry needs a model."
            )
        }
        let global = config.agents.permissions
        checkPermissions(
            PermissionsOverride(
                directories: global.directories, urls: global.urls, allowedCommands: global.allowedCommands,
                deniedCommands: global.deniedCommands
            ),
            label: "agents.permissions"
        )

        var hosts: Set<String> = []
        require(!config.github.hosts.isEmpty, "github.hosts needs at least one host.")
        for entry in config.github.hosts {
            require(isHostName(entry.host), "github.hosts: \"\(entry.host)\" must be a bare host name.")
            require(hosts.insert(entry.host.lowercased()).inserted, "github.hosts lists \(entry.host) twice.")
        }

        var repositories: Set<String> = []
        for repository in config.repositories {
            let label = "repositories: \(repository.name)"
            require(isRepositoryName(repository.name), "\(label) must look like owner/repo.")
            checkPermissions(repository.permissions, label: "\(label) permissions")
            require(
                hosts.contains(repository.host.lowercased()),
                "\(label) uses host \(repository.host), which isn't in github.hosts."
            )
            require(
                repositories.insert("\(repository.host)/\(repository.name)".lowercased()).inserted,
                "\(label) is listed twice."
            )
            for harness in [repository.defaultHarness].compactMap({ $0 }) + repository.harnesses {
                require(isHarnessID(harness), "\(label): \"\(harness)\" isn't a valid harness id.")
            }
            require(
                repository.grok.sandbox.isEmpty || GrokSettings.sandboxProfiles.contains(repository.grok.sandbox),
                "\(label): grok.sandbox must be empty or one of \(GrokSettings.sandboxProfiles.joined(separator: ", "))."
            )
            require(
                repository.autopilot.settleHours.map { $0.isFinite && $0 >= 0 } ?? true,
                "\(label): autopilot.settleHours must be a number of hours, zero or more."
            )
            require(
                repository.autopilot.replySettleMinutes.map { $0.isFinite && $0 >= 0 } ?? true,
                "\(label): autopilot.replySettleMinutes must be a number of minutes, zero or more."
            )
            require((repository.talkToAuthorAfter ?? 1) >= 1, "\(label): talkToAuthorAfter must be at least 1.")
            if let harness = repository.autopilot.harness {
                require(isHarnessID(harness), "\(label): autopilot.harness \"\(harness)\" isn't a valid harness id.")
                require(
                    repository.harnesses.isEmpty || repository.harnesses.contains(harness),
                    "\(label): autopilot.harness isn't in the harnesses allow-list."
                )
            }
            // Only a repository's own choice: one that follows review.defaultHarness is checked when a review starts.
            require(
                repository.harnesses.isEmpty || repository.defaultHarness.map(repository.harnesses.contains) != false,
                "\(label): defaultHarness isn't in the harnesses allow-list."
            )
        }
        return problems
    }

    // Host, owner, repository, and harness names all become path components or URL parts.

    static func isHostName(_ value: String) -> Bool {
        value.wholeMatch(of: /[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*(:[0-9]{1,5})?/) != nil
    }

    static func isRepositoryName(_ value: String) -> Bool {
        guard let match = value.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_-]*\/([A-Za-z0-9._-]+)/) else {
            return false
        }
        return match.1 != "." && match.1 != ".."
    }

    public static func isHarnessID(_ value: String) -> Bool {
        value.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]*/) != nil
    }
}
