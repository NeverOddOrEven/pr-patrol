import PRPatrolCore
import SwiftUI

/// What an automatic review runs with and where that came from, then what each tool can't give of it (SPEC §11).
/// For Settings, where the notes are about every tool, and for one repository, where they are about its tool.
struct AutomaticPermissionsNotes: View {
    let automatic: Permissions.Automatic
    let agents: [AgentKind]

    var body: some View {
        ForEach(automatic.lines, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
        ForEach(agents, id: \.self) { kind in
            ForEach(automatic.support(for: kind).notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
        }
    }
}
