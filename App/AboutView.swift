import AppKit
import SwiftUI

struct AboutCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About AI Backup") { openWindow(id: "about") }
        }
        CommandGroup(after: .newItem) {
            Button("About AI Backup") { openWindow(id: "about") }
        }
    }
}

struct AboutView: View {
    private let website = URL(string: "https://aomega.co/")!

    var body: some View {
        VStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .scaledToFit()
                .frame(width: 96, height: 96)
                .accessibilityHidden(true)

            Text("AI Backup").font(.largeTitle.bold())
            if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                Text("Version \(version)").foregroundStyle(.secondary)
            }
            Text("Encrypted backups for local AI chats.")
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            Link("Renat \"MpaK\" Ibragimov · aomega.co · Made in Austin ☆ Texas", destination: website)
                .padding(.top, 10)
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 26)
        .frame(minWidth: 420)
    }
}
