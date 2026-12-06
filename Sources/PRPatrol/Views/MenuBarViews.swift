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
        if unseen.isEmpty {
            Text("Nothing needs attention")
        } else {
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
