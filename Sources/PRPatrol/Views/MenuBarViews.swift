import PRPatrolCore
import SwiftUI

struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let unseen = model.overviews.count { !$0.unseen.isEmpty }
        HStack {
            Image(systemName: "arrow.triangle.pull")
            if unseen > 0 { Text(String(unseen)) }
        }
        .accessibilityLabel("PR Patrol, \(unseen) unseen")
    }
}

struct MenuBarList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let unseen = model.overviews.filter { !$0.unseen.isEmpty }
        let running = model.activeSessions
        let waiting = model.overviews.filter { $0.pendingRun != nil }
        if let home = model.homeLabel {
            Text("Home: \(home)")
            Divider()
        }
        if !running.isEmpty {
            Section("Running") {
                ForEach(running) { session in
                    if session.heldBy == nil, let overview = model.overviews.first(where: { $0.id == session.prKey }) {
                        Button("\(overview.pr.repo)#\(String(overview.pr.number))  \(session.kind == .review ? session.mode.rawValue : session.kind.title)") {
                            model.open(overview.id)
                        }
                    }
                }
            }
        }
        if !waiting.isEmpty {
            Section("Findings ready") {
                ForEach(waiting.prefix(10)) { overview in
                    Button("\(overview.pr.repo)#\(String(overview.pr.number))  \(String(overview.pr.title.prefix(60)))") { model.open(overview.id) }
                }
            }
        }
        if unseen.isEmpty, running.isEmpty, waiting.isEmpty {
            Text("Nothing needs attention")
        } else if !unseen.isEmpty {
            ForEach(unseen.prefix(10)) { overview in
                Button("\(overview.pr.repo)#\(String(overview.pr.number))  \(String(overview.pr.title.prefix(60)))") {
                    model.open(overview.id)
                }
            }
        }
        Divider()
        if !model.sweepCandidates.isEmpty {
            Button("Review \(model.sweepCandidates.count) Unreviewed…") {
                model.showMainWindow?()
                NSApp.activate()
                model.showSweep()
            }
        }
        Button("Open PR Patrol") {
            model.showMainWindow?()
            NSApp.activate()
        }
        Button("Refresh") { model.refresh() }
        Divider()
        Button("Quit PR Patrol") { NSApp.terminate(nil) }
    }
}
