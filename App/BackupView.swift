import AppKit
import BackupCore
import SwiftUI

struct BackupView: View {
    @Bindable var model: BackupModel
    @State private var search = ""
    @State private var archivedOnly = false
    @State private var password = ""
    @State private var confirmation = ""

    @State private var scheduling = false
    @State private var incremental = false
    @State private var cadence: BackupCadence = .daily
    @State private var includeFuture = false

    private var visible: [ChatCandidate] {
        (model.discovery?.chats ?? []).filter { chat in
            (!archivedOnly || chat.archived) && (search.isEmpty
                || chat.title.localizedCaseInsensitiveContains(search)
                || chat.project.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Back Up").font(.largeTitle)
                Spacer()
                Button("Schedule…") {
                    scheduling = true
                    includeFuture = model.selection.count == model.discovery?.chats.count
                    model.prepareBackup()
                }
                .controlSize(.large)
                .disabled(!model.canBackUp)
                Button("Backup") {
                    scheduling = false
                    incremental = false
                    model.prepareBackup()
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .disabled(!model.canBackUp)
            }
            Picker("Agent", selection: Binding(get: { model.source }, set: model.changeSource)) {
                ForEach(BackupModel.Source.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .onChange(of: model.source) { clearFilters() }
            .onChange(of: model.selectedFolder) { clearFilters() }
            sourceControls
            destinationControls
            if let discovery = model.discovery {
                if let warning = discovery.warnings.first, warning != model.desktopIssue {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).lineLimit(2).help(warning)
                }
                if discovery.chats.isEmpty {
                    Text(discovery.warnings.isEmpty ? "No local chats found. Choose another folder or rescan after starting a chat." : "No readable chats were discovered.")
                    Spacer()
                } else {
                    let shown = visible
                    HStack {
                        TextField("Search titles and projects", text: $search)
                        if model.source != .antigravity { Toggle("Archived only", isOn: $archivedOnly) }
                        Button("Select Only Shown") { model.selection = Set(shown.map(\.id)) }
                            .disabled(shown.isEmpty)
                        Button("Clear") { model.selection.removeAll() }
                    }
                    List(shown) { chat in
                        Toggle(isOn: Binding(get: { model.selection.contains(chat.id) }, set: { selected in
                            if selected { model.selection.insert(chat.id) } else { model.selection.remove(chat.id) }
                        })) {
                            VStack(alignment: .leading) {
                                HStack {
                                    Text(verbatim: chat.title).lineLimit(2)
                                    if chat.archived { Image(systemName: "archivebox").accessibilityLabel("Archived") }
                                }
                                Text(verbatim: chat.project).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                    .overlay {
                        if shown.isEmpty { Text("No chats match these filters.").foregroundStyle(.secondary) }
                    }
                    HStack {
                        let selected = model.selection
                        let hidden = selected.count - shown.filter { selected.contains($0.id) }.count
                        if selected.isEmpty {
                            Text("Select at least one chat to enable Backup.")
                        } else {
                            Text("\(selected.count) of \(discovery.chats.count) selected")
                            if hidden > 0 {
                                Text("\(hidden) selected outside filter").foregroundStyle(.orange)
                            }
                            Spacer()
                            if model.source != .cursor && model.source != .antigravity {
                                let size = discovery.chats.lazy.filter { selected.contains($0.id) }
                                    .reduce(Int64(0)) { $0 + $1.fingerprint.bytes }
                                Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file) + " of transcripts")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } else {
                if !model.isBusy && model.destinationFolder != nil {
                    Text("Choose the \(model.source.label) source above to load your chats and enable Backup.")
                }
                Spacer()
            }
            if let saved = model.savedBackup {
                if let version = saved.version {
                    Text((saved.scheduled ? "Schedule added. " : "") + version.storageSummary)
                        .font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    Label(saved.partial ? "Partial backup saved and verified." : "Encrypted backup saved and verified.",
                          systemImage: saved.partial ? "exclamationmark.triangle" : "checkmark.circle")
                    Spacer()
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([saved.url]) }
                }
            }
        }
        .disabled(model.isBusy)
        .sheet(isPresented: Binding(get: { model.pendingBackup != nil }, set: { if !$0 { model.pendingBackup = nil } }),
               onDismiss: { password = ""; confirmation = "" }) {
            if let snapshot = model.pendingBackup { confirm(snapshot) }
        }
    }

    private func clearFilters() {
        search = ""
        archivedOnly = false
    }

    private func folderPath(_ url: URL) -> some View {
        Text(verbatim: url.path).font(.callout).foregroundStyle(.secondary)
            .lineLimit(1).truncationMode(.middle).help(url.path)
    }

    @ViewBuilder private var sourceControls: some View {
        HStack {
            Button(model.hasFolder ? "Change \(model.source.label) Source…" : "Choose \(model.source.label) Source…") { model.connect() }
            if model.hasFolder { Button("Rescan") { model.scan() } }
            if model.hasFolder || model.folderIssue != nil {
                Button("Forget Source") { model.forget() }
            }
            if let url = model.selectedFolder { folderPath(url) }
        }
        if let issue = model.folderIssue { Text(issue).foregroundStyle(.orange) }
        if model.discovery?.chats.isEmpty != false {
            Text(verbatim: "Choose \(model.source.location). Press ⇧⌘G to enter a path.")
                .font(.callout).foregroundStyle(.secondary)
        }
        switch model.source {
        case .claude:
            HStack {
                Button(model.hasDesktop ? "Change Desktop Sessions Folder…" : "Add Desktop Sessions Folder…") {
                    model.connect(desktopMetadata: true)
                }
                if model.hasDesktop || model.desktopIssue != nil {
                    Button("Forget Desktop Folder") { model.forget(desktopMetadata: true) }
                }
                if let url = model.selectedDesktop { folderPath(url) }
            }
            if let issue = model.desktopIssue { Text(issue).foregroundStyle(.orange) }
            if model.hasDesktop && !model.hasFolder {
                Text("Desktop sessions supply titles and archive status only. Choose the Claude Code source above to enable Backup.")
            } else if !model.hasDesktop {
                Text("Optional. Add Claude’s claude-code-sessions folder for Desktop titles and archive status.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        case .codex:
            Text("Includes active and archived local chats from sessions and archived_sessions.")
                .font(.callout).foregroundStyle(.secondary)
        case .antigravity:
            Text("Quit Antigravity before backup. Includes local App chats and transcript recovery. External files and cloud sessions are excluded.")
                .font(.callout).foregroundStyle(.secondary)
        case .cursor:
            Text("Quit Cursor if its history is changing. This reader supports legacy SQLite text chats. Grok Build’s new session store needs a separate reader.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var destinationControls: some View {
        HStack {
            Button(model.destinationFolder == nil ? "Choose Destination…" : "Change Destination…") {
                model.chooseDestination()
            }
            if let url = model.destinationFolder {
                folderPath(url)
                Button("Clear Destination") { model.setDestination(nil) }
            } else if model.source == .codex, let suggested = model.suggestedCodexDestination {
                Text("No chats in \(suggested.lastPathComponent). Choose it again to allow saving here.")
                    .font(.callout)
            } else {
                Text("An empty folder is fine. You can also choose it when saving.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        if let notice = model.destinationNotice { Text(notice).font(.callout) }
    }

    private func confirm(_ snapshot: BackupSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(scheduling ? "Schedule \(model.source.label) backups" :
                    (snapshot.isPartial ? "Review partial backup" : "Save encrypted backup")).font(.title2)
            if scheduling {
                Picker("Repeat", selection: $cadence) {
                    ForEach(BackupCadence.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                if model.selection.count == model.discovery?.chats.count {
                    Toggle("Include all chats found in future scans", isOn: $includeFuture)
                }
                if !includeFuture {
                    Text("Only the \(model.selection.count) selected chats will be tracked. Moved chats may be skipped.")
                }
                Text("The first backup runs now. Keep AI Backup running or enable background checks in Schedules. Each schedule keeps its own folder access and a vault key in the login Keychain until removed.")
                    .font(.callout)
            } else {
                Toggle("Incremental backup", isOn: $incremental)
            }
            if incremental || scheduling {
                Text("AI Backup.aivault keeps every version and reuses unchanged data. Use the same password for all agents sharing this folder.").font(.callout)
            }
            let warnings = snapshot.warnings.count + snapshot.chats.reduce(0) { $0 + $1.omissions.count }
            Text("\(snapshot.chats.count) included · \(snapshot.skipped.count) skipped · \(warnings) \(warnings == 1 ? "warning" : "warnings")")
            if snapshot.isPartial {
                ScrollView { Text(verbatim: snapshot.captureNotes.joined(separator: "\n")).textSelection(.enabled) }
                    .frame(maxHeight: scheduling ? 80 : 145)
            }
            if let url = model.destinationFolder {
                HStack {
                    Text("Save to")
                    folderPath(url)
                    Button("Change…") { model.chooseDestination() }
                }
            }
            Text("Save the password separately. Recovery requires it. An external drive can protect you if this Mac fails.")
            SecureField("Backup password", text: $password)
            SecureField("Confirm password", text: $confirmation)
            let validLength = ArchiveWriter.passwordBytes.contains(password.utf8.count)
            let matches = password.utf8.elementsEqual(confirmation.utf8)
            if !validLength {
                Text("Use 20–256 UTF-8 bytes. Current length is \(password.utf8.count) bytes.").font(.callout)
            } else if !confirmation.isEmpty && !matches {
                Text("The passwords differ.").font(.callout).foregroundStyle(.orange)
            }
            HStack {
                Button("Cancel", role: .cancel) { model.pendingBackup = nil }
                Spacer()
                Button(scheduling ? (snapshot.isPartial ? "Schedule Partial Backup…" : "Save & Schedule…") :
                        (snapshot.isPartial ? "Save Partial Backup…" : (model.destinationFolder == nil ? "Choose Backup Location…" : "Save Backup"))) {
                    model.saveBackup(password: password, incremental: incremental,
                                     cadence: scheduling ? cadence : nil, includeFuture: includeFuture)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!validLength || !matches)
            }
        }
        .padding(22)
        .frame(width: 510)
    }
}
