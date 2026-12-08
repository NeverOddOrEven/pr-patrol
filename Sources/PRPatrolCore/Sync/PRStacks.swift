import Foundation

/// Open pull requests in one repository that build on one another: each one's base branch is the branch of the one
/// below it. Usually a chain, sometimes a tree.
public struct PRStack: Equatable, Sendable, Identifiable {
    public struct Member: Equatable, Sendable, Identifiable {
        public var key: String
        public var number: Int
        public var title: String
        public var headRef: String
        /// The key of the pull request it is stacked on. Nil for the bottom of the stack, which targets a branch
        /// that has no open pull request of its own.
        public var parent: String?
        /// How many pull requests are under it.
        public var depth: Int

        public var id: String { key }
    }

    /// From the bottom up. In a tree, each pull request is followed by everything stacked on it.
    public var members: [Member]

    public var id: String { members.first?.key ?? "" }

    public func member(_ key: String) -> Member? { members.first { $0.key == key } }

    public func children(of key: String) -> [Member] { members.filter { $0.parent == key } }

    /// How many of the pull request's ancestors are in `listed`: how far to indent it in a list of those.
    public func depth(of key: String, among listed: Set<String>) -> Int {
        var depth = 0
        var current = member(key)?.parent
        while let parent = current {
            if listed.contains(parent) { depth += 1 }
            current = member(parent)?.parent
        }
        return depth
    }

    /// What Review Stack offers: each open, eligible member, from the bottom up, chosen to start with unless it is
    /// approved; and the rest, with why not. Those still reach each review as context.
    public func reviewPlan(among overviews: [PROverview]) -> StackPlan {
        plan(among: overviews) { overview in
            let pr = overview.pr
            if !pr.eligible { return .skipped(pr.exclusion.map { "not eligible: \($0)" } ?? "not eligible") }
            return Approval.mark(overview) == nil ? .chosen(nil) : .offered("Approved")
        }
    }

    /// What Fix Stack offers: each open member, chosen to start with when it has open feedback. One without can still be
    /// chosen, for a fix that belongs in it.
    public func fixPlan(among overviews: [PROverview]) -> StackPlan {
        plan(among: overviews) { overview in
            let pr = overview.pr
            let open = FeedbackContext.openFeedback(in: pr.detail)
            if open > 0 { return .chosen(open == 1 ? "1 open comment" : "\(open) open comments") }
            // A poll reads the discussion only of pull requests that are eligible or have tracked threads.
            return .offered(pr.detail == nil || !pr.eligible ? "Feedback not read yet" : "No open feedback")
        }
    }

    private enum Offer {
        case chosen(String?), offered(String), skipped(String)
    }

    private func plan(among overviews: [PROverview], offer: (PROverview) -> Offer) -> StackPlan {
        let byKey = Dictionary(overviews.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var plan = StackPlan()
        for member in members {
            guard let overview = byKey[member.key] else {
                plan.skipped.append(.init(key: member.key, reason: "not known"))
                continue
            }
            guard overview.pr.state == .open else {
                plan.skipped.append(.init(key: member.key, reason: "not open"))
                continue
            }
            switch offer(overview) {
            case .chosen(let note): plan.choices.append(.init(key: member.key, chosen: true, note: note))
            case .offered(let note): plan.choices.append(.init(key: member.key, chosen: false, note: note))
            case .skipped(let reason): plan.skipped.append(.init(key: member.key, reason: reason))
            }
        }
        return plan
    }

    /// "Stacked on #12, with #14 on top of it", for a tooltip.
    public func summary(of key: String) -> String {
        guard let member = member(key) else { return "" }
        func name(_ other: Member) -> String { "#\(other.number)" }
        let above = children(of: key).map(name)
        var parts: [String] = []
        if let parent = member.parent.flatMap(self.member) {
            parts.append("Stacked on \(name(parent))")
        } else {
            parts.append("The bottom of a stack of \(members.count) pull requests")
        }
        if !above.isEmpty {
            let list = above.count > 1 ? above.dropLast().joined(separator: ", ") + " and " + above.last! : above[0]
            parts.append("\(list) \(above.count == 1 ? "is" : "are") stacked on it")
        }
        return parts.joined(separator: ". ") + "."
    }
}

/// The members of a stack that Review Stack or Fix Stack offers, each chosen or not to start with, and the rest.
public struct StackPlan: Equatable, Sendable {
    public struct Choice: Equatable, Sendable, Identifiable {
        public var key: String
        public var chosen: Bool
        /// Said beside it, such as why it isn't chosen to start with.
        public var note: String?
        public var id: String { key }
    }

    public struct Skipped: Equatable, Sendable, Identifiable {
        public var key: String
        public var reason: String
        public var id: String { key }
    }

    /// From the bottom up.
    public var choices: [Choice] = []
    public var skipped: [Skipped] = []

    public var chosen: [String] { choices.filter(\.chosen).map(\.key) }
}

public enum PRStacks {
    /// The stacks among the open pull requests, each with two members or more.
    public static func find(in prs: [PRRecord]) -> [PRStack] {
        let open = prs.filter { $0.state == .open }.sorted { $0.number < $1.number }
        // A fork's branch can share a name with one of the repository's own without being it, so only a branch
        // in the repository itself can be another pull request's base. The oldest pull request from a branch speaks for it.
        var byHead: [String: PRRecord] = [:]
        for pr in open where pr.headRepository?.caseInsensitiveCompare(pr.repo) == .orderedSame {
            let branch = "\(pr.repoKey)\n\(pr.headRef)"
            if byHead[branch] == nil { byHead[branch] = pr }
        }
        var parents: [String: String] = [:]
        for pr in open {
            if let below = byHead["\(pr.repoKey)\n\(pr.baseRef)"], below.key != pr.key { parents[pr.key] = below.key }
        }
        // Two branches with a pull request into each other have no bottom.
        for pr in open {
            var seen: Set<String> = [pr.key]
            var current = parents[pr.key]
            while let key = current {
                if !seen.insert(key).inserted {
                    parents[key] = nil
                    break
                }
                current = parents[key]
            }
        }

        var children: [String: [PRRecord]] = [:]
        for pr in open {
            if let parent = parents[pr.key] { children[parent, default: []].append(pr) }
        }
        var stacks: [PRStack] = []
        for bottom in open where parents[bottom.key] == nil && children[bottom.key] != nil {
            var members: [PRStack.Member] = []
            func add(_ pr: PRRecord, depth: Int) {
                members.append(.init(
                    key: pr.key, number: pr.number, title: pr.title, headRef: pr.headRef, parent: parents[pr.key], depth: depth
                ))
                for child in children[pr.key] ?? [] { add(child, depth: depth + 1) }
            }
            add(bottom, depth: 0)
            stacks.append(PRStack(members: members))
        }
        return stacks
    }
}
