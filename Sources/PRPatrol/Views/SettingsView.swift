import PRPatrolCore
import ServiceManagement
import SwiftUI

enum SettingsTab: Hashable {
    case general, github, tools, repositories, notifications, storage
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.settingsTab) {
            Tab("General", systemImage: "gearshape", value: .general) { SettingsPane { GeneralSettings() } }
            Tab("GitHub", systemImage: "network", value: .github) { SettingsPane { GitHubSettings() } }
            Tab("Tools", systemImage: "cpu", value: .tools) { SettingsPane { AgentSettings() } }
            Tab("Repositories", systemImage: "folder", value: .repositories) { SettingsPane { RepositorySettings() } }
            Tab("Notifications", systemImage: "bell", value: .notifications) { SettingsPane { NotificationSettings() } }
            Tab("Storage", systemImage: "internaldrive", value: .storage) { SettingsPane { StorageSettings() } }
        }
        .frame(width: 780, height: 580)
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
            LabeledContent("Right now", value: model.preventingSleep ? "Keeping the Mac awake" : "The Mac may sleep")
        }
        LaunchAtLogin()
        AutopilotSettings()
        Section("Review defaults") {
            EnumPicker("Mode of automatic reviews", selection: model.binding(\.review.mode))
                .help("Reviews you start always open a terminal. This is for reviews PR Patrol starts on its own.")
            EnumPicker("Post mode", selection: model.binding(\.review.postMode))
            EnumPicker("Interactive posting", selection: model.binding(\.review.interactivePost))
            EnumPicker("Minimum severity", selection: model.binding(\.review.minSeverity))
            Toggle("Attribution footer", isOn: model.binding(\.review.attributionFooter))
            Toggle("Reply and resolve fixed findings", isOn: model.binding(\.review.resolveFixed))
            Toggle("Let @mentions in a review notify", isOn: model.binding(\.review.allowMentions))
                .help("Off, a mention the agent wrote reads the same and notifies nobody.")
            CommitField("Image domains", value: model.config.review.imageDomains.joined(separator: ", ")) { text in
                model.update { $0.review.imageDomains = commaList(text) }
            }
            .help("Where an image the agent wrote may load from, such as example.com, subdomains included. An image from anywhere else is posted as its alt text.")
            Stepper(value: model.binding(\.review.talkToAuthorAfter), in: 1...20) {
                Text("Answer a thread for \(model.config.review.talkToAuthorAfter) rounds, then say \"Talk to the author\"")
            }
            .help("A round is a run of comments by others that you answered. After this many on one of PR Patrol's threads, no more answers are drafted until you reply by hand.")
        }
    }
}

/// The global defaults for reviews PR Patrol starts on its own. A repository turns autopilot on, and can replace the
/// settle time, the gate, the harness, the tool and the permission mode (Settings → Repositories).
private struct AutopilotSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let autopilot = model.config.autopilot
        Section {
            Stepper(value: model.binding(\.autopilot.settleHours), in: 0...168, step: 0.5) {
                Text("Review once the content has been unchanged for \(autopilot.settleHours.formatted()) hours")
            }
            Stepper(value: model.binding(\.autopilot.replySettleMinutes), in: 0...1_440, step: 5) {
                Text("Answer replies once they have been quiet for \(autopilot.replySettleMinutes.formatted()) minutes")
            }
            .help("How long an author's replies to PR Patrol's threads must have been quiet before a follow-up run answers them.")
            Toggle("Limit reviews started in a day", isOn: Binding(
                get: { autopilot.dailyLimit != nil },
                set: { on in model.update { $0.autopilot.dailyLimit = on ? 10 : nil } }
            ))
            if let limit = autopilot.dailyLimit {
                Stepper("At most \(limit) a day", value: Binding(
                    get: { limit }, set: { value in model.update { $0.autopilot.dailyLimit = value } }
                ), in: 1...500)
            }
            Toggle("Hold findings in Ready to Post (the gate)", isOn: model.binding(\.autopilot.gate))
                .help("Instead of posting them. Each is one click in Ready to Post.")
            Toggle("Hold findings below a confidence", isOn: Binding(
                get: { autopilot.confidenceFloor != nil },
                set: { on in model.update { $0.autopilot.confidenceFloor = on ? 0.5 : nil } }
            ))
            if let floor = autopilot.confidenceFloor {
                Stepper("Below \(floor.formatted(.number.precision(.fractionLength(2))))", value: Binding(
                    get: { floor }, set: { value in model.update { $0.autopilot.confidenceFloor = (value * 100).rounded() / 100 } }
                ), in: 0...1, step: 0.05)
                .help("Findings that state a confidence below this wait in Ready to Post; the rest are posted. Findings that state none are posted.")
            }
            Picker("Permissions", selection: model.binding(\.autopilot.permissions.mode)) {
                ForEach(PermissionMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Toggle("Sandbox commands", isOn: model.binding(\.autopilot.permissions.sandbox))
            AutomaticPermissionsNotes(automatic: model.config.automaticPermissions(for: nil), agents: AgentKind.allCases)
        } header: {
            Text("Autopilot")
        } footer: {
            Text("A repository turns autopilot on, in Settings → Repositories. Its reviews run in the background and post as you, "
                + "unless the gate holds them. They never run with looser permissions than a review you start in the same "
                + "repository: of the two, the tighter applies. The lines above are for the permissions in Settings → Tools; "
                + "a repository that sets its own says what applies there. A sweep, from Your Move, makes the same reviews at once.")
        }
    }
}

private struct NotificationSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            Toggle("Dock badge", isOn: model.binding(\.notifications.dockBadge))
            Picker("Badge counts", selection: model.binding(\.notifications.dockBadgeCounts)) {
                Text("Pull requests that need me").tag(DockBadgeCounts.yourMove)
                Text("Pull requests with unseen activity").tag(DockBadgeCounts.unseen)
            }
            .disabled(!model.config.notifications.dockBadge)
            Toggle("Bounce Dock icon", isOn: model.binding(\.notifications.dockBounce))
            Toggle("Menu bar item", isOn: model.binding(\.notifications.menuBarExtra))
            Toggle("System notifications", isOn: model.binding(\.notifications.systemNotifications))
        } footer: {
            Text("System notifications ask for permission when first turned on.")
        }
        Section("Events") {
            Toggle("New pull request", isOn: model.binding(\.notifications.events.newPR))
            Toggle("Pull request updated", isOn: model.binding(\.notifications.events.prUpdated))
            Toggle("Thread reply", isOn: model.binding(\.notifications.events.threadReply))
            Toggle("Review submitted on my pull request", isOn: model.binding(\.notifications.events.notifiesOnReviewSubmitted))
            Toggle("New feedback on my pull request", isOn: model.binding(\.notifications.events.notifiesOnNewFeedback))
            Toggle("Thread resolved", isOn: model.binding(\.notifications.events.threadResolved))
            Toggle("Mentioned", isOn: model.binding(\.notifications.events.mentioned))
            Toggle("Review finished", isOn: model.binding(\.notifications.events.reviewFinished))
            Toggle("Review failed", isOn: model.binding(\.notifications.events.reviewFailed))
            Toggle("Findings ready in an interactive session", isOn: model.binding(\.notifications.events.findingsReady))
            Toggle("A fix later in the stack may be gone", isOn: model.binding(\.notifications.events.stackFixLost))
            Toggle("Autopilot or a sweep posted a review", isOn: model.binding(\.notifications.events.autopilotPosted))
            Toggle("A review autopilot made waits in Ready to Post", isOn: model.binding(\.notifications.events.autopilotHeld))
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
                "Keep run history for \(model.config.storage.runRetentionDays) days after a pull request closes",
                value: model.binding(\.storage.runRetentionDays), in: 0...3650
            )
        }
        DiskSettings()
    }
}

private struct LaunchAtLogin: View {
    @State private var status = SMAppService.mainApp.status
    @State private var problem: String?

    var body: some View {
        Section("Startup") {
            Toggle("Launch at login", isOn: Binding(get: { status == .enabled || status == .requiresApproval }, set: set))
            if status == .requiresApproval {
                LabeledContent("Waiting for your approval in System Settings") {
                    Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                }
            }
            if let problem {
                Text(problem).foregroundStyle(.red).textSelection(.enabled)
            }
        }
        .onAppear { status = SMAppService.mainApp.status }
    }

    private func set(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
        status = SMAppService.mainApp.status
    }
}

private struct DiskSettings: View {
    @Environment(AppModel.self) private var model
    @State private var usage: [(name: String, bytes: Int64)] = []
    @State private var result: String?
    @State private var cleaning = false
    @State private var confirming = false

    var body: some View {
        Section("Disk usage") {
            if usage.isEmpty {
                ProgressView().controlSize(.small)
            }
            ForEach(usage, id: \.name) { item in
                LabeledContent(item.name, value: item.bytes.formatted(.byteCount(style: .file)))
            }
            HStack {
                Button("Clean Up Worktrees Now") { confirming = true }.disabled(cleaning)
                Button("Measure Again") { Task { await measure() } }
            }
            if let result { Text(result).textSelection(.enabled) }
        }
        .task(id: model.paths.root) { await measure() }
        .confirmationDialog("Remove every worktree without a running session?", isPresented: $confirming) {
            Button("Remove Worktrees", role: .destructive) {
                cleaning = true
                Task {
                    result = await model.cleanUpWorktrees()
                    cleaning = false
                    await measure()
                }
            }
        } message: {
            Text("Run history is kept, and a review checks its worktree out again.")
        }
    }

    private func measure() async {
        let paths = model.paths
        usage = await Task.detached {
            [("Mirrors", paths.mirrors), ("Worktrees", paths.worktrees), ("Run history", paths.runs), ("Logs", paths.logs)]
                .map { (name: $0.0, bytes: DiskUsage.bytes(at: $0.1)) }
        }.value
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
