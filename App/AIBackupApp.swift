import AppKit
import BackupCore
import SwiftUI

@main
enum Application {
    @MainActor static func main() {
        SnapshotReader.cleanAbandonedSQLiteCopies()
        if CommandLine.arguments.contains("--run-schedules") {
            do { try ScheduleStore.perform(.check) }
            catch { exit(EXIT_FAILURE) }
        } else {
            AIBackupApp.main()
        }
    }
}

struct AIBackupApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("AI Backup") {
            RootView()
                .frame(minWidth: 830, minHeight: 560)
        }
        .defaultSize(width: 960, height: 650)
        .commands { AboutCommands() }

        Window("About AI Backup", id: "about") {
            AboutView()
        }
        .defaultPosition(.center)
        .windowResizability(.contentSize)
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        ScheduleManager.shared.start()
        if let resource = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: resource) {
            NSApp.applicationIconImage = icon
        }
    }
}
