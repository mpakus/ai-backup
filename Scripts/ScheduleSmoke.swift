import BackupCore
import Foundation
import Security

// Invoked only by schedule-smoke.sh in an isolated sandbox with a synthetic profile.
@main @MainActor
enum ScheduleSmoke {
    enum Failure: Error { case check(String) }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure.check(message) }
    }

    static func wait(_ model: BackupModel) async throws {
        for _ in 0..<1000 where model.isBusy { try await Task.sleep(for: .milliseconds(20)) }
        try check(!model.isBusy, "timeout")
        if let error = model.error { throw Failure.check(error) }
    }

    static func main() async {
        do { try await exercise() }
        catch { print("FAIL", error); exit(1) }
    }

    static func exercise() async throws {
        let base = URL.applicationSupportDirectory
        guard let bundle = Bundle.main.bundleIdentifier, bundle.hasPrefix("org.aibackup.qa.smoke"),
              base.path.contains("/Containers/\(bundle)/") else { throw Failure.check("isolated sandbox required") }
        let token = String(bundle.suffix(36))
        let stage = FileManager.default.temporaryDirectory.appending(path: "aib-sqlite-" + token)
        if CommandLine.arguments.contains("--run-schedules") {
            SnapshotReader.cleanAbandonedSQLiteCopies()
            try ScheduleStore.perform(.check)
            return
        }
        let root = base.appending(path: "fixture")
        let profile = root.appending(path: "profile")
        let directory = root.appending(path: "backups")
        let file = directory.appending(path: BackupVault.filename)
        let jobs = base.appending(path: "AI Backup/schedules.json")
        let password = "temporary synthetic fixture password"
        let fm = FileManager.default
        let model = BackupModel()
        if CommandLine.arguments.contains("--prepare") {
            try check(try ScheduleStore.perform(.check).isEmpty, "expected empty QA store")
            let project = profile.appending(path: "-project")
            try fm.createDirectory(at: project, withIntermediateDirectories: true)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let id = UUID().uuidString.lowercased()
            let text = """
            {"sessionId":"\(id)","type":"user","message":{"role":"user","content":"Synthetic question"}}
            {"sessionId":"\(id)","type":"assistant","message":{"role":"assistant","content":"First reply"}}
            """
            try Data(text.utf8).write(to: project.appending(path: id + ".jsonl"))
            model.scan(replacingWith: profile)
            try await wait(model)
            try check(model.canBackUp && model.selection.count == 1, "scan")
            model.setDestination(directory)
            model.prepareBackup()
            try await wait(model)
            model.saveBackup(password: password, incremental: true, cadence: .hourly, includeFuture: true)
            try await wait(model)
            try check(model.savedBackup?.scheduled == true, "schedule setup")
            // Make the first run overdue without changing the system clock.
            var state = try JSONSerialization.jsonObject(with: Data(contentsOf: jobs)) as! [[String: Any]]
            var schedule = state[0]["schedule"] as! [String: Any]
            schedule["nextRun"] = 1
            state[0]["schedule"] = schedule
            try JSONSerialization.data(withJSONObject: state).write(to: jobs, options: .atomic)
            try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try Data().write(to: stage.appending(path: ".aib-stage"))
            try Data().write(to: stage.appending(path: "history.sqlite"))
            print("PASS schedule setup, bookmarks, verified first version and Keychain round trip")
            return
        }
        let state = try Data(contentsOf: jobs)
        guard let job = try JSONDecoder().decode([ScheduledJob].self, from: state).first else {
            throw Failure.check("missing job")
        }
        defer { _ = try? ScheduleStore.perform(.remove(job.id)) }
        try check(!fm.fileExists(atPath: stage.path), "abandoned staging folder")
        print("PASS abandoned SQLite staging removed on runner startup")
        try check(job.schedule.failure == nil, job.schedule.failure ?? "worker")
        let key = try BackupVault.unlock(file, password: password)
        let versions = try BackupVault.history(in: file, key: key).versions
        try check(versions.count == 2 && versions[0].newChunks == 0, "one overdue run")
        for forbidden in [password, key.base64EncodedString(), "Synthetic question"] {
            try check(!state.contains(Data(forbidden.utf8)), "private content in scheduler state")
        }
        try check(try ScheduleStore.perform(.pause(job.id, true))[0].schedule.paused, "pause")
        try check(try !ScheduleStore.perform(.pause(job.id, false))[0].schedule.paused, "resume")
        let moved = root.appending(path: "moved.aivault")
        try fm.moveItem(at: file, to: moved)
        do {
            try ScheduleStore.create(job, version: versions[0], vault: file, password: password)
            throw Failure.check("unexpected schedule creation")
        } catch let error as LocalizedError {
            try check(error.errorDescription?.contains("Backup saved and verified") == true, "post-save setup failure")
        }
        let failed = try ScheduleStore.perform(.run(job.id))[0].schedule
        try check(failed.failure != nil && failed.lastVerified == versions[0] && !fm.fileExists(atPath: file.path), "missing vault")
        try fm.moveItem(at: moved, to: file)
        let retry = try ScheduleStore.perform(.run(job.id))[0].schedule
        try check(retry.failure == nil && retry.lastVerified?.reusedChunks == versions[0].reusedChunks, "retry")
        let item = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: bundle + ".vault",
                    kSecAttrAccount as String: job.id.uuidString] as [String: Any]
        let storage = jobs.deletingLastPathComponent().path
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: storage)
        let failedRemoval = try? ScheduleStore.perform(.remove(job.id))
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: storage)
        try check(failedRemoval == nil, "expected read-only schedule store")
        try check(SecItemCopyMatching(item as CFDictionary, nil) == errSecSuccess, "failed removal lost vault key")
        try check(try ScheduleStore.perform(.check).first?.id == job.id, "failed removal lost job")
        try check(try ScheduleStore.perform(.remove(job.id)).isEmpty, "removal")
        try check(SecItemCopyMatching(item as CFDictionary, nil) == errSecItemNotFound, "credential cleanup")
        print("PASS failed removal retained the job and key, successful retry removed both")
        print("PASS one catch-up, no new payloads, pause, resume, missing vault, retry and removal")
        try fm.removeItem(at: profile)
        model.selectBackup(file)
        model.unlock(password: "intentionally incorrect password")
        do { try await wait(model) } catch { }
        try check(model.error != nil && model.versions.isEmpty, "wrong password")
        model.unlock(password: password)
        try await wait(model)
        try check(model.versions.count == 3, "version count")
        model.openVersion(versions[1].id)
        try await wait(model)
        try check(model.openedBackup?.chats.first?.messages.last?.text == "First reply", "offline recovery")
        let transfer = root.appending(path: "transfer")
        try fm.createDirectory(at: transfer, withIntermediateDirectories: false)
        let newPassword = String(repeating: "🔑", count: 6)
        model.prepareMigration()
        try await wait(model)
        try check((model.migrationEstimate ?? 0) > 0, "migration estimate")
        model.migrationEstimate = nil
        model.saveMigration(in: transfer, password: newPassword)
        try await wait(model)
        let exported = transfer.appending(path: BackupVault.filename)
        try check(model.savedMigration == exported, "migration destination")
        try fm.removeItem(at: file)
        let receiver = BackupModel()
        receiver.selectBackup(exported)
        receiver.unlock(password: newPassword)
        try await wait(receiver)
        try check(receiver.versions.map(\.id) == [versions[1].id], "unselected versions in migration")
        receiver.openVersion(versions[1].id)
        try await wait(receiver)
        try check(receiver.openedBackup == model.openedBackup, "offline migration")
        print("PASS one-version migration with a fresh password after removing the original vault")
        let replica = root.appending(path: "replica.aivault")
        try fm.copyItem(at: exported, to: replica)
        let chat = CapturedChat(providerID: "claude-code", nativeID: "demo", project: "QA", title: "Fixture",
                                archived: false, messages: [.init(role: .assistant, text: "Final turn")],
                                source: [], omissions: ["Missing image"])
        let snapshot = BackupSnapshot(chats: [chat])
        _ = try BackupVault.append(snapshot, to: exported, password: newPassword)
        model.selectBackup(exported)
        model.unlock(password: newPassword)
        try await wait(model)
        model.prepareChanges(base: versions[1].id, target: snapshot.id)
        try await wait(model)
        try check(model.change?.notes == snapshot.captureNotes, "export review")
        model.exportChanges(in: transfer)
        try await wait(model)
        guard let changes = model.savedChanges else { throw Failure.check("delta path") }
        try fm.removeItem(at: exported)
        receiver.changeSource(to: .codex)
        receiver.scan(replacingWith: transfer)
        try await wait(receiver)
        try check(receiver.destinationFolder == transfer && !receiver.canBackUp, "delta-only destination")
        receiver.selectBackup(changes)
        try check(receiver.backupToUnlock == nil && receiver.error?.contains("Apply Changes") == true, "standalone delta")
        print("PASS delta-only destination and direct-open guidance")
        receiver.selectBackup(replica)
        receiver.unlock(password: newPassword)
        try await wait(receiver)
        receiver.reviewChanges(changes)
        try await wait(receiver)
        try check(receiver.change?.target.id == snapshot.id && receiver.versions.count == 1, "delta review")
        receiver.applyChanges(in: root)
        try await wait(receiver)
        try check(receiver.versions.map(\.id) == [snapshot.id, versions[1].id], "applied history")
        try fm.removeItem(at: changes)
        receiver.openVersion(snapshot.id)
        try await wait(receiver)
        try check(receiver.openedBackup == snapshot, "delta recovery")
        print("PASS delta export, verified preview, apply and offline recovery with omissions")
        try fm.removeItem(at: root)
        print("PASS password retry and offline recovery of the original version after removing the schedule")
    }
}
