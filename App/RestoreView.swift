import AppKit
import BackupCore
import SwiftUI

struct RestoreView: View {
    @Bindable var model: BackupModel
    @State private var chosen: UUID?
    @State private var password = ""
    @State private var warnPlaintext = false
    @State private var choosingChanges = false

    private var chat: CapturedChat? {
        model.openedBackup?.chats.first(where: { $0.id == chosen }) ?? model.openedBackup?.chats.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Restore").font(.largeTitle)
                Spacer()
                if model.openedBackup != nil {
                    Button("Prepare Migration…") { model.prepareMigration() }
                }
                Button("Open Backup…") { model.chooseBackup() }
            }
            if let backup = model.openedBackup {
                Text(backup.createdAt.formatted(date: .abbreviated, time: .standard)).foregroundStyle(.secondary)
                if let file = model.savedMigration {
                    HStack {
                        Label("Migration vault saved and verified.", systemImage: "checkmark.circle")
                        Spacer()
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    }
                }
                if backup.isPartial {
                    DisclosureGroup("Partial backup") {
                        ScrollView {
                            Text(verbatim: backup.captureNotes.joined(separator: "\n")).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: 115)
                    }
                }
                HSplitView {
                    List(selection: $chosen) {
                        ForEach(backup.chats) { entry in
                            VStack(alignment: .leading) {
                                Text(verbatim: entry.title)
                                Text(verbatim: entry.project).font(.caption).foregroundStyle(.secondary)
                            }
                            .tag(entry.id)
                        }
                    }
                    .frame(minWidth: 185)
                    if let chat { transcript(chat) }
                }
            } else {
                ContentUnavailableView("Open an encrypted backup", systemImage: "archivebox",
                                       description: Text("Read or export your recovered chats without connecting an agent."))
            }
        }
        .disabled(model.isBusy)
        .onChange(of: model.openedBackup?.id, initial: true) {
            chosen = model.openedBackup?.chats.first?.id
        }
        .sheet(isPresented: Binding(get: { model.migrationEstimate != nil },
                                    set: { if !$0 { model.migrationEstimate = nil } })) {
            if let backup = model.openedBackup, let estimate = model.migrationEstimate {
                MigrationSheet(backup: backup, estimatedBytes: estimate) { folder, password in
                    model.migrationEstimate = nil
                    model.saveMigration(in: folder, password: password)
                }
            }
        }
        .sheet(isPresented: Binding(get: { model.backupToUnlock != nil },
                                    set: { if !$0 { model.backupToUnlock = nil } }),
               onDismiss: { password = ""; choosingChanges = false; model.error = nil }) {
            VStack(alignment: .leading, spacing: 14) {
                if model.versions.isEmpty {
                    Text("Unlock Backup").font(.title2)
                    SecureField("Backup password", text: $password)
                        .disabled(model.isBusy)
                } else if let change = model.change {
                    DeltaReview(model: model, change: change).disabled(model.isBusy)
                } else if choosingChanges && model.versions.count >= 2 {
                    DeltaPicker(versions: model.versions) { base, target in
                        choosingChanges = false
                        model.prepareChanges(base: base, target: target)
                    }.disabled(model.isBusy)
                } else {
                    Text("Choose a version").font(.title2)
                    HStack {
                        Button("Export Changes…") {
                            model.clearChanges()
                            choosingChanges = true
                        }.disabled(model.versions.count < 2)
                        Button("Apply Changes…") {
                            if let file = SourceAccess.choose(folder: false, message: "Choose the .aidelta file to review.",
                                                              prompt: "Review Changes") {
                                model.reviewChanges(file)
                            }
                        }
                    }.disabled(model.isBusy)
                    if let file = model.savedChanges {
                        HStack {
                            Label("Changes saved and verified.", systemImage: "checkmark.circle")
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                        }
                    }
                    if let id = model.appliedChanges {
                        Label("Verified version \(id.uuidString.prefix(8)).", systemImage: "checkmark.circle")
                    }
                    if model.damagedVersions > 0 {
                        Text("Unavailable versions with damaged summaries: \(model.damagedVersions)").foregroundStyle(.orange)
                    }
                    List(model.versions) { version in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(version.createdAt.formatted(date: .abbreviated, time: .standard))
                                Text(version.id.uuidString).font(.caption.monospaced()).textSelection(.enabled)
                                Text(version.description).font(.callout)
                                Text(version.storageSummary).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Open") { model.openVersion(version.id) }.buttonStyle(.bordered)
                        }.padding(.vertical, 4)
                    }
                    .frame(height: 300)
                    .disabled(model.isBusy)
                }
                if let error = model.error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                if let activity = model.activity { ProgressView(activity).controlSize(.small) }
                HStack {
                    Button(!model.isBusy && (choosingChanges || model.change != nil) ? "Back" : "Cancel", role: .cancel) {
                        if model.isBusy { model.cancel() }
                        else if choosingChanges || model.change != nil {
                            choosingChanges = false
                            model.clearChanges()
                        } else { model.backupToUnlock = nil }
                    }
                    Spacer()
                    if model.versions.isEmpty {
                        Button("Unlock") { model.unlock(password: password) }
                            .keyboardShortcut(.defaultAction)
                            .disabled(model.isBusy || password.isEmpty)
                    }
                }
            }
            .interactiveDismissDisabled(model.isBusy)
            .padding(22)
            .frame(width: model.versions.isEmpty ? 380 : 490)
        }
        .confirmationDialog("Save a plaintext transcript?", isPresented: $warnPlaintext, titleVisibility: .visible) {
            if let chat { Button("Choose Export Folder…") { model.export(chat) } }
        } message: {
            Text("Anyone with access to the exported Markdown file can read it.")
        }
    }

    private func transcript(_ chat: CapturedChat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: chat.title).font(.title2).lineLimit(2)
            if let parent = chat.parentNativeID { relatedChat("Subagent of", id: parent, from: chat) }
            if let fork = chat.forkedFromID { relatedChat("Forked from", id: fork, from: chat) }
            Text("Readable recovery · Native resume is unavailable in this build.").foregroundStyle(.secondary)
            if !chat.omissions.isEmpty {
                DisclosureGroup("Capture notes") {
                    ScrollView { Text(verbatim: chat.omissions.joined(separator: "\n")).textSelection(.enabled) }
                        .frame(maxHeight: 100)
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(chat.messages.indices, id: \.self) { index in
                        let turn = chat.messages[index]
                        VStack(alignment: .leading, spacing: 5) {
                            Text(turn.role.rawValue.capitalized).font(.headline)
                            Text(verbatim: turn.text).textSelection(.enabled)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button("Save Transcript…") { warnPlaintext = true }
        }
        .padding(.leading, 14)
        .frame(minWidth: 320)
    }

    @ViewBuilder private func relatedChat(_ label: String, id: String, from chat: CapturedChat) -> some View {
        let matches = model.openedBackup?.chats.filter { $0.providerID == chat.providerID && $0.nativeID == id } ?? []
        if matches.count == 1, let parent = matches.first, parent.id != chat.id {
            Button("\(label) \(parent.title)") { chosen = parent.id }.buttonStyle(.link).lineLimit(1)
        } else {
            Text(verbatim: "\(label) \(id)").font(.caption).textSelection(.enabled)
        }
    }
}

private struct DeltaPicker: View {
    let versions: [VaultVersion]
    let review: (UUID, UUID) -> Void
    @State private var target = 0
    @State private var base = 1

    var body: some View {
        Text("Export Changes").font(.title2)
        Text("Choose the version to send. Use the other computer’s latest version as the base. Intermediate versions stay here.")
            .fixedSize(horizontal: false, vertical: true)
        Picker("Send", selection: $target) {
            ForEach(0..<(versions.count - 1), id: \.self) { i in label(i).tag(i) }
        }
        .onChange(of: target) { if base <= target { base = target + 1 } }
        Picker("Base", selection: $base) {
            ForEach((target + 1)..<versions.count, id: \.self) { i in label(i).tag(i) }
        }
        Button("Review Changes") { review(versions[base].id, versions[target].id) }
            .disabled(base <= target)
    }

    private func label(_ i: Int) -> Text {
        let version = versions[i]
        return Text("\(version.createdAt.formatted(date: .abbreviated, time: .standard)) · \(version.chats) chats · \(version.id.uuidString.prefix(8))")
    }
}

private struct DeltaReview: View {
    let model: BackupModel
    let change: VaultDelta

    var body: some View {
        let incoming = model.incomingChanges != nil
        Text(incoming ? "Apply Changes" : "Export Changes").font(.title2)
        Text("Base · \(change.base.createdAt.formatted(date: .abbreviated, time: .standard))")
        Text(change.base.id.uuidString).font(.caption.monospaced()).textSelection(.enabled)
        Text("Target · \(change.target.createdAt.formatted(date: .abbreviated, time: .standard))")
        Text(change.target.id.uuidString).font(.caption.monospaced()).textSelection(.enabled)
        Text(change.target.description).font(.headline)
            .fixedSize(horizontal: false, vertical: true)
        Text("\(size(change.fileBytes)) transfer · \(size(change.newBytes)) new payload · \(size(change.reusedBytes)) reused")
        if change.newChunks == 0 {
            Text("Only version metadata needs to travel. Choose Back to skip this transfer.").foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if !change.notes.isEmpty {
            Label("Partial backup", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            ScrollView { Text(verbatim: change.notes.joined(separator: "\n")).textSelection(.enabled) }
                .frame(maxHeight: 90)
        }
        if change.alreadyApplied {
            Label("This version is already present and verified.", systemImage: "checkmark.circle")
        } else if incoming {
            Text("Choose the unlocked vault’s folder to add this version. Existing versions will be kept.")
                .fixedSize(horizontal: false, vertical: true)
            Button("Apply to Vault…") {
                if let folder = SourceAccess.choose(folder: true, message: "Choose the folder containing the unlocked vault.",
                                                    startingAt: model.backupToUnlock?.deletingLastPathComponent(),
                                                    prompt: "Apply Changes") {
                    model.applyChanges(in: folder)
                }
            }
        } else {
            Text("Includes all chats and saved sources in the target version. The encrypted .aidelta needs the exact base vault and its password.")
                .fixedSize(horizontal: false, vertical: true)
            Button("Save Changes…") {
                if let folder = SourceAccess.choose(folder: true, message: "Save the encrypted .aidelta in this folder.",
                                                    destination: true) {
                    model.exportChanges(in: folder)
                }
            }
        }
    }

    private func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

private struct MigrationSheet: View {
    let backup: BackupSnapshot
    let estimatedBytes: Int
    let save: (URL, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var confirmation = ""

    var body: some View {
        let sourceBytes = backup.chats.reduce(0) { $0 + $1.source.reduce(0) { $0 + $1.bytes.count } }
        let providers = Set(backup.chats.map(\.providerID)).sorted().map {
            BackupModel.Source(rawValue: $0)?.label ?? $0
        }
        let matches = password.utf8.elementsEqual(confirmation.utf8)
        VStack(alignment: .leading, spacing: 14) {
            Text("Prepare Migration").font(.title2)
            Text(backup.createdAt.formatted(date: .abbreviated, time: .standard))
            Text(verbatim: providers.joined(separator: ", ")).font(.headline)
            Text("All \(backup.chats.count) chats in this version will be copied, including their saved source files. Other versions and schedules stay on this Mac.")
            Text("\(size(sourceBytes)) of source files · Estimated vault size \(size(estimatedBytes))")
                .font(.callout).foregroundStyle(.secondary)
            if backup.isPartial {
                Label("Partial backup · \(backup.skipped.count) skipped", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                ScrollView {
                    Text(verbatim: backup.captureNotes.joined(separator: "\n")).textSelection(.enabled)
                }.frame(maxHeight: 100)
            }
            Text("Choose a separate folder for AI Backup.aivault. Saved source files may include sensitive data beyond the visible text. Keep the password separately to open this copy on another computer.")
            SecureField("Migration password", text: $password)
            SecureField("Confirm password", text: $confirmation)
            if !confirmation.isEmpty && !matches {
                Text("The passwords differ.").foregroundStyle(.orange)
            } else {
                Text("Use 20–256 UTF-8 bytes. Current length is \(password.utf8.count) bytes.").font(.callout)
            }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Spacer()
                Button(backup.isPartial ? "Save Partial Migration…" : "Choose Folder & Save…") {
                    if let directory = SourceAccess.choose(folder: true, message: "Choose a folder without an existing AI Backup.aivault.", destination: true) {
                        save(directory, password)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!matches || !ArchiveWriter.passwordBytes.contains(password.utf8.count))
            }
        }
        .padding(22)
        .frame(width: 500)
    }

    private func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
