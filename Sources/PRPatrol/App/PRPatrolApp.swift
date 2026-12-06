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

    // PR Patrol keeps watching repositories with its window closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
