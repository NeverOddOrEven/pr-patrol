import PRPatrolCore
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
            ReviewCommands(model: delegate.model)
        }

        Settings {
            SettingsView()
                .environment(delegate.model)
        }

        MenuBarExtra(isInserted: menuBarInserted) {
            MenuBarList()
                .environment(delegate.model)
        } label: {
            MenuBarLabel()
                .environment(delegate.model)
        }
    }

    private var menuBarInserted: Binding<Bool> {
        let model = delegate.model
        return Binding(
            get: { model.config.notifications.menuBarExtra },
            set: { value in
                if value != model.config.notifications.menuBarExtra {
                    model.binding(\.notifications.menuBarExtra).wrappedValue = value
                }
            }
        )
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The delegate has to be in place at launch for a click on a notification to arrive.
        model.listenForNotifications()
        Task { await model.start() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let count = model.sessionCount
        guard count > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = count == 1 ? "A review session is still running." : "\(count) review sessions are still running."
        alert.informativeText = "Quitting ends them."
            + (model.isQueueKept ? " Reviews waiting for a terminal are kept and offered again next time." : "")
        alert.addButton(withTitle: "End and Quit")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        Task {
            await model.endAllSessions()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.releaseSleep()
        ProcessGroup.killAll()
    }

    // PR Patrol keeps watching repositories with its window closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
