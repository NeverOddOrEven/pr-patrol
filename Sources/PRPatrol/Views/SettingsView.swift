import PRPatrolCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { SettingsPane { GeneralSettings() } }
            Tab("GitHub", systemImage: "network") { SettingsPane { GitHubSettings() } }
            Tab("Agents", systemImage: "cpu") { SettingsPane { AgentSettings() } }
            Tab("Repositories", systemImage: "folder") { SettingsPane { RepositorySettings() } }
            Tab("Harnesses", systemImage: "doc.text") { HarnessSettings() }
            Tab("Notifications", systemImage: "bell") { SettingsPane { NotificationSettings() } }
            Tab("Storage", systemImage: "internaldrive") { SettingsPane { StorageSettings() } }
        }
        .frame(width: 640, height: 480)
    }
}

/// A settings form that locks its controls while `config.yaml` is invalid.
private struct SettingsPane<Content: View>: View {
    @Environment(AppModel.self) private var model
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            if let error = model.configState.error {
                ConfigErrorBanner(message: error)
            }
            Form { content }
                .formStyle(.grouped)
                .disabled(model.configState.error != nil)
        }
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section("Polling and power") {
            Stepper(
                "Poll every \(model.config.pollIntervalMinutes) minutes",
                value: model.binding(\.pollIntervalMinutes), in: 1...240
            )
            EnumPicker("Prevent idle sleep", selection: model.binding(\.power.preventIdleSleep))
        }
        Section("Review defaults") {
            EnumPicker("Mode", selection: model.binding(\.review.mode))
            EnumPicker("Post mode", selection: model.binding(\.review.postMode))
            EnumPicker("Interactive posting", selection: model.binding(\.review.interactivePost))
            EnumPicker("Minimum severity", selection: model.binding(\.review.minSeverity))
            Toggle("Attribution footer", isOn: model.binding(\.review.attributionFooter))
            Toggle("Reply and resolve fixed findings", isOn: model.binding(\.review.resolveFixed))
        }
    }
}

private struct GitHubSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section("Hosts") {
            ForEach(model.config.github.hosts, id: \.host) { host in
                LabeledContent(host.host, value: host.auth.rawValue)
            }
        }
        EditInFileSection()
    }
}

private struct AgentSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            EnumPicker("Default agent", selection: model.binding(\.agents.defaultAgent))
            LabeledContent("Denied commands", value: model.config.agents.deniedCommands.joined(separator: ", "))
        }
        EditInFileSection()
    }
}

private struct RepositorySettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section("Repositories") {
            if model.config.repositories.isEmpty {
                Text("None configured.").foregroundStyle(.secondary)
            }
            ForEach(model.config.repositories, id: \.name) { repository in
                LabeledContent(repository.name, value: repository.enabled ? repository.host : "disabled")
            }
        }
        EditInFileSection()
    }
}

private struct HarnessSettings: View {
    var body: some View {
        ContentUnavailableView(
            "Harnesses",
            systemImage: "doc.text",
            description: Text("Harness management isn't built yet.")
        )
    }
}

private struct NotificationSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            Toggle("Dock badge", isOn: model.binding(\.notifications.dockBadge))
            Toggle("Bounce Dock icon", isOn: model.binding(\.notifications.dockBounce))
            Toggle("System notifications", isOn: model.binding(\.notifications.systemNotifications))
        } footer: {
            Text("Settings are saved, but nothing is delivered yet.")
        }
        Section("Events") {
            Toggle("New pull request", isOn: model.binding(\.notifications.events.newPR))
            Toggle("Pull request updated", isOn: model.binding(\.notifications.events.prUpdated))
            Toggle("Thread reply", isOn: model.binding(\.notifications.events.threadReply))
            Toggle("Thread resolved", isOn: model.binding(\.notifications.events.threadResolved))
            Toggle("Mentioned", isOn: model.binding(\.notifications.events.mentioned))
            Toggle("Review finished", isOn: model.binding(\.notifications.events.reviewFinished))
            Toggle("Review failed", isOn: model.binding(\.notifications.events.reviewFailed))
        }
    }
}

private struct StorageSettings: View {
    @Environment(AppModel.self) private var model
    @State private var chosenHome: URL?
    @State private var choosingHome = false

    var body: some View {
        Section("PR Patrol home") {
            LabeledContent("Location", value: model.paths.root.path)
            HStack {
                Button("Reveal in Finder") { model.reveal(model.paths.configFile) }
                Button("Change…") { choosingHome = true }
            }
            .fileImporter(isPresented: $choosingHome, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { chosenHome = url }
            }
            .confirmationDialog(
                "Use \(chosenHome?.path ?? "") as the PR Patrol home?",
                isPresented: .init(get: { chosenHome != nil }, set: { if !$0 { chosenHome = nil } }),
                presenting: chosenHome
            ) { url in
                Button("Move Existing Data") { Task { await model.changeHome(to: url, movingData: true) } }
                Button("Start Fresh") { Task { await model.changeHome(to: url, movingData: false) } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Start Fresh leaves the current data where it is.")
            }
        }
        Section("Retention") {
            Stepper(
                "Keep run history for \(model.config.storage.runRetentionDays) days",
                value: model.binding(\.storage.runRetentionDays), in: 0...3650
            )
        }
    }
}

private struct EditInFileSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            Button("Open config.yaml") { model.openConfigFile() }
        } footer: {
            Text("These settings are edited in config.yaml for now.")
        }
    }
}

private struct EnumPicker<Value: RawRepresentable & CaseIterable & Hashable>: View
where Value.RawValue == String, Value.AllCases: RandomAccessCollection {
    let title: String
    @Binding var selection: Value

    init(_ title: String, selection: Binding<Value>) {
        self.title = title
        _selection = selection
    }

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(Value.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
    }
}
