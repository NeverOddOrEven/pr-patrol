import PRPatrolCore
import SwiftUI

enum SidebarItem: Hashable {
    case needsAttention, myPRs, allEligible, sessions, history
    case repository(host: String, name: String)

    var title: String {
        switch self {
        case .needsAttention: "Needs Attention"
        case .myPRs: "My PRs"
        case .allEligible: "All Eligible"
        case .sessions: "Sessions"
        case .history: "History"
        case .repository(_, let name): name
        }
    }

    var symbol: String {
        switch self {
        case .needsAttention: "bell.badge"
        case .myPRs: "person"
        case .allEligible: "tray.full"
        case .sessions: "terminal"
        case .history: "clock"
        case .repository: "folder"
        }
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: SidebarItem? = .needsAttention

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: $selection) {
                Section {
                    row(.needsAttention)
                    row(.myPRs)
                    row(.allEligible)
                }
                ForEach(model.config.github.hosts, id: \.host) { host in
                    let repositories = model.config.repositories.filter {
                        $0.host.caseInsensitiveCompare(host.host) == .orderedSame
                    }
                    if !repositories.isEmpty {
                        Section(host.host) {
                            ForEach(repositories, id: \.name) { repository in
                                row(.repository(host: repository.host, name: repository.name))
                            }
                        }
                    }
                }
                Section {
                    row(.sessions)
                    row(.history)
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 240)
        } detail: {
            VStack(spacing: 0) {
                if let error = model.configState.error {
                    ConfigErrorBanner(message: error)
                }
                ContentUnavailableView(
                    (selection ?? .needsAttention).title,
                    systemImage: (selection ?? .needsAttention).symbol,
                    description: Text(emptyDescription)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .alert("PR Patrol", isPresented: .init(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.failure ?? "")
        }
    }

    private var emptyDescription: String {
        model.config.repositories.isEmpty
            ? "Add repositories to config.yaml. Pull requests appear once polling is built."
            : "Pull requests appear once polling is built."
    }

    private func row(_ item: SidebarItem) -> some View {
        Label(item.title, systemImage: item.symbol).tag(item)
    }
}

struct ConfigErrorBanner: View {
    @Environment(AppModel.self) private var model
    let message: String

    var body: some View {
        HStack(alignment: .top) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 4) {
                Text("config.yaml has an error. Still using the last valid settings.")
                    .bold()
                Text(message)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
            }
            Spacer()
            Button("Open config.yaml") { model.openConfigFile() }
        }
        .padding()
        .background(.yellow.opacity(0.12))
    }
}
