import PRPatrolCore
import SwiftUI

/// What automatic reviews are doing (SPEC §11): running now, waiting for a place, and up next with a countdown.
struct AutopilotList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let running = model.automaticRuns
        let waiting = model.queuedRuns.filter { $0.trigger.isAutomatic }
        let standing = model.autopilotStanding
        List {
            Section("Reviewing now") {
                if running.isEmpty { Text("Nothing is being reviewed in the background.").foregroundStyle(.secondary) }
                ForEach(running) { RunningRow(overview: $0) }
            }
            Section("Waiting for a place") {
                if waiting.isEmpty { Text("No review is waiting.").foregroundStyle(.secondary) }
                ForEach(waiting) { run in
                    HStack {
                        Text("\(run.position)").monospacedDigit().foregroundStyle(.secondary)
                        Label(model.label(run.prKey), systemImage: "hourglass").lineLimit(1)
                        Tag(run.trigger.title)
                        Spacer()
                        Button("Cancel") { model.cancelQueued(run) }.buttonStyle(.link)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { model.show(run.prKey) }
                }
            }
            Section {
                if standing.upNext.isEmpty, standing.due.isEmpty {
                    Text("No pull request is waiting to be reviewed.").foregroundStyle(.secondary)
                }
                ForEach(standing.upNext) { next in
                    HStack {
                        Label(model.label(next.prKey), systemImage: "clock").lineLimit(1)
                        Spacer()
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text("\(next.kind == .followUp ? "Answers" : "Reviews") in \(Self.countdown(until: next.settlesAt, now: context.date))")
                                .monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { model.show(next.prKey) }
                }
                ForEach(standing.due) { due in
                    VStack(alignment: .leading, spacing: 2) {
                        Label(model.label(due.prKey), systemImage: "exclamationmark.circle").lineLimit(1)
                        Text(model.whyNotStarted(due.prKey)).font(.caption).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { model.show(due.prKey) }
                }
            } header: {
                Text("Up next")
            } footer: {
                if let limit = standing.dailyLimit {
                    Text("\(standing.startedToday) of \(limit) automatic reviews started today.")
                }
            }
        }
        .navigationTitle("Autopilot")
        .toolbar {
            if !model.sweepCandidates.isEmpty {
                ToolbarItem {
                    Button("Review \(model.sweepCandidates.count) Unreviewed", systemImage: "play.circle") { model.showSweep() }
                        .help("Review the pull requests nobody has reviewed, in every repository you watch, without waiting for them to settle.")
                }
            }
        }
    }

    /// 00:02:01
    static func countdown(until date: Date, now: Date) -> String {
        let seconds = max(Int(date.timeIntervalSince(now).rounded(.up)), 0)
        return String(format: "%02d:%02d:%02d", seconds / 3600, seconds % 3600 / 60, seconds % 60)
    }
}

private struct RunningRow: View {
    @Environment(AppModel.self) private var model
    let overview: PROverview

    var body: some View {
        if let run = overview.latestRun {
            let problem = model.takeOverProblem(run)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Label("\(overview.pr.repo)#\(String(overview.pr.number))", systemImage: "play.circle").bold()
                    Tag(run.trigger.title)
                    Tag(run.agent.rawValue)
                    Spacer()
                    Text(run.startedAt, style: .relative).foregroundStyle(.secondary).font(.caption)
                }
                Text(overview.pr.title).lineLimit(1).font(.callout)
                HStack {
                    Button("Show") {
                        model.show(overview.id)
                        model.detailTab = .terminal
                    }
                    Button("Take Over") { model.takeOver(run) }
                        .disabled(problem != nil)
                        .help(problem ?? "Stop the background review and continue the same conversation in a terminal.")
                    Button("Cancel") { model.cancelRun(run) }
                }
                .buttonStyle(.link)
            }
            .padding(.vertical, 2)
        }
    }
}

/// The unreviewed pull requests a sweep would review, by repository, and what happens to what it finds there.
struct SweepSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: SweepRequest
    @State private var skipped: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Review \(chosen.count) unreviewed").font(.headline)
            Text("These run in the background, now, without waiting for their content to settle or for the daily limit. "
                + "They go ahead of nothing you start yourself.")
                .font(.callout).foregroundStyle(.secondary)
            List {
                ForEach(request.plan.groups) { group in
                    Section {
                        ForEach(group.prKeys, id: \.self) { key in
                            Toggle(isOn: Binding(get: { !skipped.contains(key) }, set: { if $0 { skipped.remove(key) } else { skipped.insert(key) } })) {
                                Text(model.label(key)).lineLimit(1)
                            }
                        }
                    } header: {
                        Text(group.repoName)
                    } footer: {
                        Text(request.plan.summary(of: group))
                    }
                }
            }
            .frame(minHeight: 220)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Review \(chosen.count)") {
                    model.startSweep(chosen)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen.isEmpty)
            }
        }
        .padding()
        .frame(width: 520)
    }

    private var chosen: [String] {
        request.plan.groups.flatMap(\.prKeys).filter { !skipped.contains($0) }
    }
}

extension AppModel {
    /// "owner/repo#12  Title", as far as the pull request is known.
    func label(_ prKey: String) -> String {
        guard let overview = overviews.first(where: { $0.id == prKey }) else { return prKey }
        return "\(overview.pr.repo)#\(String(overview.pr.number))  \(String(overview.pr.title.prefix(60)))"
    }

    /// Why a pull request that has settled isn't being reviewed yet.
    func whyNotStarted(_ prKey: String) -> String {
        let standing = autopilotStanding
        if standing.dueByLimit.contains(prKey) {
            return "The daily limit is reached: \(standing.startedToday) of \(standing.dailyLimit ?? 0) started today."
        }
        if standing.dueByPendingReview.contains(prKey) { return "Waiting for your pending review on it." }
        if !pollStatus.inhibitors.isEmpty { return "Polling is paused while the Mac is locked, inactive or asleep." }
        let running = automaticRuns.count
        if running >= config.review.maxConcurrent {
            let ahead = queuedRuns.count
            return "No free place: \(ahead == 0 ? "all \(config.review.maxConcurrent) are in use" : "\(ahead) \(ahead == 1 ? "review is" : "reviews are") ahead")."
        }
        return "Starts after the next poll."
    }
}
