import PRPatrolCore
import SwiftUI

/// What a review will be told, or was told: the prompt, how the agent starts, and which instruction
/// files it inherits. Collapsed to one line until asked for.
struct BriefingView: View {
    let briefing: ReviewBriefing
    /// When given, each inherited file gets a switch, and what is switched off is collected here.
    var excluded: Binding<Set<String>>?
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 12) {
                if let unavailable = briefing.unavailable {
                    Text(unavailable).font(.caption).foregroundStyle(.secondary)
                }
                LaunchDetail(launch: briefing.launch)
                if let analysis = briefing.analysis {
                    InstructionDetail(analysis: analysis, expected: briefing.expected, agent: briefing.launch.agent, excluded: excluded)
                }
                block("Prompt", briefing.prompt)
            }
            .padding(.top, 6)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Briefing")
                Text(briefing.summary).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func block(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.bold())
            ScrollView {
                Text(text).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 140)
            .padding(6)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
        }
    }
}

struct LaunchDetail: View {
    let launch: LaunchRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Launch").font(.caption.bold())
            Text(([launch.executable] + launch.arguments).map(quoted).joined(separator: " "))
                .font(.caption.monospaced()).textSelection(.enabled)
            Text("In \(launch.workingDirectory)").font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
            if !launch.worktreeFiles.isEmpty {
                Text("Written for the agent: \(launch.worktreeFiles.joined(separator: ", "))")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func quoted(_ argument: String) -> String {
        argument.contains(where: { $0.isWhitespace || "\"'$`\\".contains($0) }) ? "'\(argument.replacingOccurrences(of: "'", with: "'\\''"))'" : argument
    }
}

struct InstructionDetail: View {
    let analysis: InstructionAnalysis
    let expected: [ExpectedFile]
    let agent: AgentKind
    var excluded: Binding<Set<String>>?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            inherited
            if let excluded, !excluded.wrappedValue.isEmpty {
                // Instruction files can carry guardrails the agent would otherwise honour.
                Text("Repository instructions can include guardrails, for example \"never run migrations\". The agent has full shell access in this worktree, so leaving a file out also leaves out what it forbids.")
                    .font(.caption).foregroundStyle(.orange)
            }
            if !analysis.changes.isEmpty {
                section("The PR changes agent files", rows: analysis.changes.map { change in
                    let what = change.isInstructions
                        ? (change.inBase ? "base version used instead" : "not used: the base branch has no such file")
                        : "removed from the worktree"
                    return "\(change.path) (\(change.change.rawValue)) — \(what)"
                }, empty: "")
            }
            if !analysis.riskyImports.isEmpty {
                section("Imports the PR can influence", rows: analysis.riskyImports.map { item in
                    item.kind == .outsideRepository
                        ? "\(item.file) imports \(item.target), outside the repository"
                        : "\(item.file) imports \(item.target), which the PR changes"
                }, empty: "")
            }
            if !expected.isEmpty {
                section("Also expected, outside the repository (not controlled by PR Patrol)", rows: expected.map { $0.path }, empty: "")
            }
            if analysis.truncated {
                Text("The PR changes too many files to list them all.").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private var inherited: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Inherited from the base branch").font(.caption.bold())
            if analysis.files.inherited.isEmpty {
                Text("None: the base branch has no instruction files.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(analysis.files.inherited, id: \.path) { file in
                HStack(alignment: .firstTextBaseline) {
                    if let excluded, file.skipped == nil {
                        Toggle("", isOn: Binding(
                            get: { file.excluded != .chosen && !(file.excluded == .repository) },
                            set: { on in
                                if on { excluded.wrappedValue.remove(file.path) } else { excluded.wrappedValue.insert(file.path) }
                            }
                        ))
                        .labelsHidden()
                        .disabled(file.excluded == .repository)
                        .help(file.excluded == .repository ? "Left out by this repository's instructionExcludes setting." : "Give the agent this file.")
                    }
                    Text(description(of: file)).font(.caption).textSelection(.enabled)
                }
            }
        }
    }

    private func description(of file: AgentConfigSanitizer.Report.Inherited) -> String {
        var text = "\(file.path) — read by \(file.readBy.isEmpty ? "no known agent" : file.readBy.map(\.rawValue).joined(separator: ", "))"
        if let skipped = file.skipped { text += " — not loaded: \(skipped == .tooLarge ? "too large" : "a link that leaves the repository")" }
        switch file.excluded {
        case .chosen: text += " — switched off for this run"
        case .repository: text += " — off by repository setting"
        case nil: break
        }
        return text
    }

    private func section(_ title: String, rows: [String], empty: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.bold())
            if rows.isEmpty {
                Text(empty).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(rows, id: \.self) { Text($0).font(.caption).textSelection(.enabled) }
        }
    }
}
