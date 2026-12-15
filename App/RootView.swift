import SwiftUI

struct RootView: View {
    enum Page: String, CaseIterable { case backup = "Back Up", restore = "Restore", schedules = "Schedules", plugins = "Plugins" }
    @State private var page: Page = .backup
    @State private var model = BackupModel()

    var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Page.allCases, id: \.self) { option in
                    Button {
                        if page != option { model.error = nil }
                        page = option
                    } label: {
                        Label(option.rawValue, systemImage: icon(option))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(5)
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.isBusy)
                    .foregroundStyle(page == option ? Color.accentColor : Color.primary)
                    .accessibilityAddTraits(page == option ? .isSelected : [])
                }
                Spacer()
            }
            .padding(12)
            .navigationSplitViewColumnWidth(170)
        } detail: {
            VStack(alignment: .leading, spacing: 14) {
                if let error = model.error, model.backupToUnlock == nil {
                    HStack(alignment: .firstTextBaseline) {
                        Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red).lineLimit(3).help(error)
                        Spacer()
                        Button("Dismiss") { model.error = nil }
                    }
                }
                if let activity = model.activity, model.backupToUnlock == nil {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(activity)
                        Spacer()
                        Button("Cancel") { model.cancel() }
                    }
                }
                Group {
                    switch page {
                    case .backup: BackupView(model: model)
                    case .restore: RestoreView(model: model)
                    case .schedules: SchedulesView()
                    case .plugins:
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Plugins").font(.largeTitle)
                            Label("Claude Code", systemImage: "checkmark.circle")
                            Text("Back up local project transcripts and read them offline.").foregroundStyle(.secondary)
                            Label("Codex", systemImage: "checkmark.circle")
                            Text("Read active and archived local chats, including compressed sessions.").foregroundStyle(.secondary)
                            Label("Cursor", systemImage: "checkmark.circle")
                            Text("Read text chats from recognized legacy SQLite history.").foregroundStyle(.secondary)
                            Label("Antigravity", systemImage: "checkmark.circle")
                            Text("Recover local App chats from SQLite or their companion transcripts.").foregroundStyle(.secondary)
                            Spacer()
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(22)
        }
        .task { model.loadRemembered() }
    }

    private func icon(_ page: Page) -> String {
        switch page {
        case .backup: "archivebox"
        case .restore: "clock.arrow.circlepath"
        case .schedules: "calendar.badge.clock"
        case .plugins: "puzzlepiece.extension"
        }
    }
}
