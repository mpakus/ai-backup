import BackupCore
import ServiceManagement
import SwiftUI

extension VaultVersion {
    var storageSummary: String {
        let bytes = ByteCountFormatter.string(fromByteCount: Int64(reusedBytes), countStyle: .file)
        return "\(newChunks) new chunks · \(reusedChunks) reused (\(bytes))"
    }

    var description: String {
        let names = providers.map { BackupModel.Source(rawValue: $0)?.label ?? $0 }
        return "\(names.joined(separator: ", ")) · \(chats) chats" + (partial ? " · Partial" : "")
    }
}

struct SchedulesView: View {
    private let manager = ScheduleManager.shared
    private let service = SMAppService.agent(plistName: "org.aibackup.schedule.plist")
    @Environment(\.scenePhase) private var scenePhase
    @State private var status = SMAppService.Status.notRegistered
    @State private var serviceError: String?
    @State private var removing: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Schedules").font(.largeTitle)
                Spacer()
                if manager.busy { ProgressView().controlSize(.small) }
                Button("Refresh") { refresh() }.disabled(manager.busy)
            }
            Text("AI Backup checks every minute while open. A missed run catches up once when the app starts.")
            HStack {
                let registered = status == .enabled || status == .requiresApproval
                Button(registered ? "Disable Background Checks" : "Enable Background Checks") {
                    do {
                        if registered { try service.unregister() } else { try service.register() }
                        serviceError = nil
                    } catch { serviceError = error.localizedDescription }
                    status = service.status
                }
                if status == .requiresApproval {
                    Button("Approve in System Settings…") { SMAppService.openSystemSettingsLoginItems() }
                } else {
                    Text(status == .enabled ? "Checks every 5 minutes while logged in." : "Optional. Run backups after quitting the app.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            if let message = manager.error ?? serviceError { Text(message).foregroundStyle(.red) }
            Divider()
            if manager.jobs.isEmpty {
                ContentUnavailableView("No schedules", systemImage: "calendar.badge.clock",
                                       description: Text("In Back Up, select chats and choose Schedule… to save the first version."))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(manager.jobs) { job in
                            jobView(job)
                            Divider()
                        }
                    }
                }
                .disabled(manager.busy)
            }
        }
        .onAppear { refresh() }
        .onChange(of: scenePhase) { if scenePhase == .active { refresh() } }
        .confirmationDialog("Remove schedule and Keychain access?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { id in
            Button("Remove Schedule", role: .destructive) { manager.perform(.remove(id)) }
        } message: { _ in
            Text("All saved versions stay in the vault. Keep your password to open them.")
        }
    }

    private func refresh() {
        status = service.status
        manager.perform(.check)
    }

    private func jobView(_ job: ScheduledJob) -> some View {
        let plan = job.schedule
        let name = BackupModel.Source(rawValue: plan.providerID)?.label ?? plan.providerID
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("\(name) · \(plan.cadence.rawValue)").font(.headline)
                Spacer()
                Text(plan.selectedCount.map { "\($0) selected" } ?? "All chats, including new")
            }
            Group {
                Label(job.sourcePath, systemImage: "folder")
                Label(job.destinationPath + "/" + BackupVault.filename, systemImage: "externaldrive")
            }.font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            if let last = plan.lastVerified {
                Label("Verified \(last.createdAt.formatted()) · \(last.chats) chats" + (last.partial ? " · Partial, review in Restore" : ""),
                      systemImage: last.partial ? "exclamationmark.triangle" : "checkmark.circle")
                    .foregroundStyle(last.partial ? Color.orange : Color.primary)
                Text(last.storageSummary).font(.callout).foregroundStyle(.secondary)
            }
            if let failure = plan.failure { Text(failure).foregroundStyle(.red) }
            HStack {
                Text(plan.paused ? "Paused" : "\(plan.failure == nil ? "Next" : "Retry") \(plan.nextRun.formatted())")
                Spacer()
                Button("Run Now") { manager.perform(.run(job.id)) }
                Button(plan.paused ? "Resume" : "Pause") { manager.perform(.pause(job.id, !plan.paused)) }
                Button("Remove…", role: .destructive) { removing = job.id }
            }
        }
    }
}
