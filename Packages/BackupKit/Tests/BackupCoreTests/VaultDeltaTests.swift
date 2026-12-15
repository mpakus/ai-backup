@testable import BackupCore
import Foundation
import Testing

@Suite struct VaultDeltaTests {
    private let password = "only synthetic fixture data"
    private let block = Data(repeating: 7, count: 256 * 1024)

    private func snapshot(_ text: String, file: Data, partial: Bool = false) -> BackupSnapshot {
        let chat = CapturedChat(providerID: "codex", nativeID: "test", project: "Private project",
                                title: "Private title", archived: false,
                                messages: [ChatMessage(role: .assistant, text: text)],
                                source: [SourceEntry(name: "private.bin", bytes: file)],
                                omissions: partial ? ["Missing attachment"] : [])
        return BackupSnapshot(chats: [chat], skipped: partial ? ["Skipped fixture"] : [],
                              warnings: partial ? ["Partial fixture"] : [])
    }

    private func withBase(_ test: (URL, URL, URL, Data, BackupSnapshot) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let vault = folder.appending(path: "source.aivault")
        let copy = folder.appending(path: "receiver.aivault")
        let base = snapshot("First reply", file: block)
        _ = try BackupVault.create(base, at: vault, password: password)
        try FileManager.default.copyItem(at: vault, to: copy)
        try test(vault, copy, folder.appending(path: "changes.aidelta"), BackupVault.unlock(vault, password: password), base)
    }

    @Test func skipsIntermediateVersionsAndVerifiesTheIndependentResult() throws {
        try withBase { vault, copy, delta, key, base in
            let other = Data(repeating: 9, count: block.count)
            _ = try BackupVault.append(snapshot("Last reply", file: other), to: vault, key: key)
            _ = try BackupVault.append(snapshot("Middle reply", file: block), to: vault, key: key)
            let target = snapshot("Last reply", file: block + other + other, partial: true)
            let latest = try BackupVault.append(target, to: vault, key: key)
            #expect(latest.newChunks == 0)
            let original = try Data(contentsOf: vault)
            let preview = try VaultDelta.prepare(from: vault, key: key, base: base.id, target: target.id)
            #expect(preview.newChunks == 2)
            #expect(preview.reusedBytes == block.count * 2)
            #expect(preview.notes == target.captureNotes)
            try preview.write(from: vault, key: key, to: delta)
            let data = try Data(contentsOf: delta)
            #expect(data.count == preview.fileBytes)
            #expect(data.count < original.count)
            for text in ["Last reply", "Private project", "private.bin", "Skipped fixture", password] {
                #expect(!data.contains(Data(text.utf8)))
            }
            #expect(try Data(contentsOf: vault) == original)
            try FileManager.default.removeItem(at: vault)
            let check = try VaultDelta.preview(delta, for: copy, key: key)
            #expect(check.target == latest)
            #expect(!check.alreadyApplied)
            let result = try VaultDelta.apply(delta, to: copy, key: key, expected: check)
            #expect(!result.alreadyApplied)
            let once = try Data(contentsOf: copy)
            #expect(try VaultDelta.apply(delta, to: copy, key: key).alreadyApplied)
            #expect(try Data(contentsOf: copy) == once)
            try FileManager.default.removeItem(at: delta)
            #expect(try BackupVault.history(in: copy, key: key).versions.map(\.id) == [target.id, base.id])
            #expect(try BackupVault.read(copy, id: base.id, key: key) == base)
            #expect(try BackupVault.read(copy, id: target.id, key: key) == target)
        }
    }

    @Test func sendsOnlyObjectsMissingFromTheBase() {
        let a = Data(repeating: 1, count: 32)
        let b = Data(repeating: 2, count: 32)
        let c = Data(repeating: 3, count: 32)
        let d = Data(repeating: 4, count: 32)
        #expect(missingObjects(base: [a, b, c], target: [a, b, d, d]) == [d])
        #expect(missingObjects(base: [a, b], target: [b, a]).isEmpty)
        #expect(missingObjects(base: [a, b], target: [a, b]).isEmpty)
    }

    @Test func metadataOnlyAndEarlyInsertTransfers() throws {
        try withBase { vault, copy, delta, key, base in
            let same = snapshot("First reply", file: block)
            _ = try BackupVault.append(same, to: vault, key: key)
            let preview = try VaultDelta.prepare(from: vault, key: key, base: base.id, target: same.id)
            #expect(preview.newBytes == 0)
            try preview.write(from: vault, key: key, to: delta)
            let before = try Data(contentsOf: delta)
            #expect(throws: BackupError.exists) { try preview.write(from: vault, key: key, to: delta) }
            #expect(try Data(contentsOf: delta) == before)
            _ = try VaultDelta.apply(delta, to: copy, key: key)
            let inserted = snapshot("First reply", file: Data([0]) + block)
            _ = try BackupVault.append(inserted, to: vault, key: key)
            let second = try VaultDelta.prepare(from: vault, key: key, base: same.id, target: inserted.id)
            #expect(second.newChunks == 2)
            #expect(second.newBytes == block.count + 1)
            let next = delta.appendingPathExtension("next")
            try second.write(from: vault, key: key, to: next)
            _ = try VaultDelta.apply(next, to: copy, key: key)
            #expect(try BackupVault.read(copy, id: inserted.id, key: key) == inserted)
            #expect(try VaultDelta.apply(delta, to: copy, key: key).alreadyApplied)
            #expect(throws: (any Error).self) { try VaultDelta.prepare(from: vault, key: key, base: same.id, target: base.id) }
        }
    }

    @Test func refusesTamperingTruncationWrongVaultAndSwappedPreview() throws {
        try withBase { vault, copy, delta, key, base in
            let target = snapshot("Second", file: block)
            _ = try BackupVault.append(target, to: vault, key: key)
            let transfer = try VaultDelta.prepare(from: vault, key: key, base: base.id, target: target.id)
            try transfer.write(from: vault, key: key, to: delta)
            let data = try Data(contentsOf: delta)
            let before = try Data(contentsOf: copy)
            var changed = [data.prefix(10), data.dropLast(), data + Data([1])]
            for i in [0, 8, 12, data.count - 1] {
                var bad = data
                bad[i] ^= 0xff
                changed.append(bad)
            }
            for bad in changed {
                try bad.write(to: delta)
                #expect(throws: (any Error).self) { try VaultDelta.apply(delta, to: copy, key: key) }
                #expect(try Data(contentsOf: copy) == before)
            }
            try data.write(to: delta)
            let link = delta.appendingPathExtension("link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: delta)
            #expect(throws: BackupError.unsafeFile) { try VaultDelta.apply(link, to: copy, key: key) }
            let other = vault.appendingPathExtension("other")
            _ = try BackupVault.create(base, at: other, password: password)
            let otherKey = try BackupVault.unlock(other, password: password)
            #expect(throws: VaultDelta.Failure.invalid) { try VaultDelta.apply(delta, to: other, key: otherKey) }
            let version = try BackupVault.append(snapshot("Third", file: block), to: vault, key: key)
            let next = try VaultDelta.prepare(from: vault, key: key, base: base.id, target: version.id)
            try FileManager.default.removeItem(at: delta)
            try next.write(from: vault, key: key, to: delta)
            #expect(throws: VaultDelta.Failure.invalid) { try VaultDelta.apply(delta, to: copy, key: key, expected: transfer) }
            #expect(try Data(contentsOf: copy) == before)
        }
    }

    @Test func rejectsDuplicateMissingAndMalformedAuthenticatedInventory() throws {
        try withBase { vault, copy, delta, key, base in
            let target = try BackupVault.append(snapshot("Second", file: block), to: vault, key: key)
            let transfer = try VaultDelta.prepare(from: vault, key: key, base: base.id, target: target.id)
            try transfer.write(from: vault, key: key, to: delta)
            let db = try VaultDatabase(vault, writable: false)
            let keys = try BackupVault.Keys(key, header: db.value("SELECT body FROM header"))
            let data = try Data(contentsOf: delta)
            let boundary = 12 + data[8..<12].reduce(0) { $0 * 256 + Int($1) }
            let json = try keys.open(data[12..<boundary], context: VaultDelta.magic)
            let original = try JSONDecoder().decode(VaultDelta.Envelope.self, from: json)
            let object = try #require(original.objects.first)
            let extra = VaultDelta.Object(id: Data(repeating: 0, count: 32), length: object.length, digest: object.digest)
            let malformed = VaultDelta.Object(id: object.id, length: Int.max, digest: object.digest)
            let before = try Data(contentsOf: copy)
            for objects in [[], [object, object], [object, extra], [malformed]] {
                let altered = VaultDelta.Envelope(vault: original.vault, base: base.id, baseDigest: original.baseDigest,
                                                  summary: original.summary, index: original.index, objects: objects)
                let sealed = try keys.seal(JSONEncoder().encode(altered), context: VaultDelta.magic)
                let length = withUnsafeBytes(of: UInt32(sealed.count).bigEndian) { Data($0) }
                let raw = VaultDelta.magic + length + sealed + data[boundary...]
                try raw.write(to: delta)
                #expect(throws: VaultDelta.Failure.invalid) { try VaultDelta.apply(delta, to: copy, key: key) }
            }
            #expect(try Data(contentsOf: copy) == before)
        }
    }

    @Test func rejectsDivergenceMissingOrResealedBaseAndDamagedReuse() throws {
        try withBase { vault, copy, delta, key, base in
            let target = snapshot("New", file: block)
            _ = try BackupVault.append(target, to: vault, key: key)
            let transfer = try VaultDelta.prepare(from: vault, key: key, base: base.id, target: target.id)
            try transfer.write(from: vault, key: key, to: delta)
            let before = try Data(contentsOf: copy)
            for change in ["advanced", "conflict", "missing", "resealed", "damaged"] {
                try before.write(to: copy, options: .atomic)
                let db = try VaultDatabase(copy, writable: true)
                switch change {
                case "advanced":
                    _ = try BackupVault.append(snapshot("Scheduled", file: block), to: copy, key: key)
                case "conflict":
                    let duplicate = BackupSnapshot(id: target.id, chats: base.chats)
                    _ = try BackupVault.append(duplicate, to: copy, key: key)
                case "missing": try db.run("DELETE FROM versions")
                case "resealed":
                    try db.run("DELETE FROM versions")
                    _ = try BackupVault.append(base, to: copy, key: key)
                default: try db.run("UPDATE objects SET body=zeroblob(length(body))")
                }
                let changed = try Data(contentsOf: copy)
                let expected: VaultDelta.Failure = ["advanced", "conflict"].contains(change) ? .conflict : .base
                #expect(throws: expected) { try VaultDelta.apply(delta, to: copy, key: key) }
                #expect(try Data(contentsOf: copy) == changed)
            }
        }
    }

    @Test func refusesTriggersThatCouldRemoveEarlierVersions() throws {
        try withBase { vault, copy, delta, key, base in
            let target = try BackupVault.append(snapshot("New", file: block), to: vault, key: key)
            let transfer = try VaultDelta.prepare(from: vault, key: key, base: base.id, target: target.id)
            try transfer.write(from: vault, key: key, to: delta)
            let db = try VaultDatabase(copy, writable: true)
            try db.run("CREATE TRIGGER erase AFTER INSERT ON versions BEGIN DELETE FROM versions WHERE rowid = 1; END")
            let before = try Data(contentsOf: copy)
            #expect(throws: BackupError.unsupported) { try VaultDelta.apply(delta, to: copy, key: key) }
            #expect(throws: BackupError.unsupported) {
                try BackupVault.append(snapshot("Scheduled", file: block), to: copy, key: key)
            }
            #expect(try Data(contentsOf: copy) == before)
            #expect(try BackupVault.read(copy, id: base.id, key: key) == base)
        }
    }

    @Test func cancellationDuringImportRestoresThePreviousFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "source.aivault")
        let copy = folder.appending(path: "receiver.aivault")
        let delta = folder.appending(path: "changes.aidelta")
        let base = try BackupVault.create(snapshot("Start", file: block), at: source, password: password)
        try FileManager.default.copyItem(at: source, to: copy)
        let key = try BackupVault.unlock(copy, password: password)
        var bytes = Data()
        for i in 0..<64 { bytes.append(Data(repeating: UInt8(i), count: block.count)) }
        let target = try BackupVault.append(snapshot("New", file: bytes), to: source, key: key)
        try VaultDelta.prepare(from: source, key: key, base: base.id, target: target.id).write(from: source, key: key, to: delta)
        let before = try Data(contentsOf: copy)
        let operation = Task.detached { try VaultDelta.apply(delta, to: copy, key: key) }
        defer { operation.cancel() }
        let journal = copy.path + "-journal"
        for _ in 0..<3000 {
            if FileManager.default.fileExists(atPath: journal) { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        operation.cancel()
        await #expect(throws: CancellationError.self) { try await operation.value }
        #expect(try Data(contentsOf: copy) == before)
        #expect(try BackupVault.history(in: copy, key: key).versions == [base])
    }

    @Test func concurrentScheduledAppendCannotBeOverwritten() throws {
        try withBase { vault, copy, delta, key, base in
            let target = snapshot("Target", file: block)
            let scheduled = snapshot("Scheduled", file: block)
            _ = try BackupVault.append(target, to: vault, key: key)
            try VaultDelta.prepare(from: vault, key: key, base: base.id, target: target.id).write(from: vault, key: key, to: delta)
            DispatchQueue.concurrentPerform(iterations: 2) { index in
                do {
                    if index == 0 { _ = try BackupVault.append(scheduled, to: copy, key: key) }
                    else { _ = try VaultDelta.apply(delta, to: copy, key: key) }
                } catch VaultDelta.Failure.conflict where index == 1 {
                    // The scheduler acquired the writer lock first.
                } catch { Issue.record(error) }
            }
            let ids = try BackupVault.history(in: copy, key: key).versions.map(\.id)
            #expect(ids == [scheduled.id, base.id] || ids == [scheduled.id, target.id, base.id])
            #expect(try BackupVault.read(copy, id: base.id, key: key) == base)
            #expect(try BackupVault.read(copy, id: scheduled.id, key: key) == scheduled)
            if ids.contains(target.id) { #expect(try BackupVault.read(copy, id: target.id, key: key) == target) }
        }
    }
}
