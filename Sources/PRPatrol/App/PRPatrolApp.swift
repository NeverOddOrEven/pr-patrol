import SwiftUI

@main
struct PRPatrolApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("PR Patrol", id: "main") {
            MainView()
                .environment(delegate.model)
        }
        .defaultSize(width: 1100, height: 700)
        .commands {
            TextEditingCommands()
        }

        Settings {
            SettingsView()
                .environment(delegate.model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { await model.start() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let count = model.activeSessions.count
        guard count > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = count == 1 ? "A review session is still running." : "\(count) review sessions are still running."
        alert.informativeText = "Quitting ends them."
        alert.addButton(withTitle: "End and Quit")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        Task {
            await model.endAllSessions()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    // PR Patrol keeps watching repositories with its window closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
