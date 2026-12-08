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
        if !running.isEmpty {
            Section("Running") {
                ForEach(running) { session in
                    if let overview = model.overviews.first(where: { $0.id == session.prKey }) {
                        Button("\(overview.pr.repo)#\(String(overview.pr.number))  \(session.kind == .fix ? "fixing" : session.kind == .fixStack ? "fixing the stack" : session.kind == .rebase ? "rebasing" : session.kind == .blank ? "on its branch" : session.mode.rawValue)") {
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
        Button("Open PR Patrol") {
            model.showMainWindow?()
            NSApp.activate()
        }
        Button("Refresh") { model.refresh() }
        Divider()
        Button("Quit PR Patrol") { NSApp.terminate(nil) }
    }
}
