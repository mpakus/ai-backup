@testable import BackupCore
@testable import VaultReader
import Foundation
import Testing

@Suite struct ReaderCommandTests {
    private let secret = String(repeating: "🧰", count: 6)

    #if os(macOS) || os(Linux)
    @Test func appliesFrozenMacDeltaToTheOriginalBaseOnly() throws {
        try withVault { file, output in
            let fixture = try Vector.load()
            let db = try VaultDatabase(file, writable: true)
            try db.run("DELETE FROM versions WHERE rowid=2")
            try db.run("DELETE FROM objects WHERE id=?", [fixture.objects[5][0]])
            let json = try #require(Bundle.module.url(forResource: "delta-v1", withExtension: "json", subdirectory: "Fixtures"))
            let data = try JSONDecoder().decode(Data.self, from: Data(contentsOf: json))
            let delta = output.appendingPathExtension("aidelta")
            try data.write(to: delta)
            let command = ["apply", file.path, delta.path]
            let before = try Data(contentsOf: file)
            #expect(throws: (any Error).self) { try ReaderCommand.run(command, password: "incorrect synthetic password") }
            #expect(try Data(contentsOf: file) == before)
            let report = try ReaderCommand.run(command, password: secret)
            #expect(report.contains("Applied") && report.contains("partial"))
            #expect(!report.contains("Café"))
            let after = try Data(contentsOf: file)
            #expect(try ReaderCommand.run(command, password: secret).contains("Already applied"))
            #expect(try Data(contentsOf: file) == after)
            try FileManager.default.removeItem(at: delta)
            let key = try BackupVault.unlock(file, password: secret)
            for snapshot in vaultFixtureSnapshots() {
                #expect(try BackupVault.read(file, id: snapshot.id, key: key) == snapshot)
            }
            #expect(try ReaderCommand.run(["verify", file.path, "--all"], password: secret).contains("Verified 2"))
        }
    }
    #endif

    @Test func listsAndVerifiesWithoutDisplayingConversationText() throws {
        try withVault { file, _ in
            let versions = try ReaderCommand.run(["list", file.path], password: secret)
            #expect(versions.contains("BBBBBBBB-0000-0000-0000-000000000001"))
            #expect(versions.contains("antigravity"))
            #expect(versions.contains("partial"))
            #expect(!versions.contains("Café"))
            let report = try ReaderCommand.run(["verify", file.path, "--all"], password: secret)
            #expect(report.contains("Verified 2"))
            #expect(!report.contains("First version only"))
            #expect(throws: (any Error).self) { try ReaderCommand.run(["list", file.path, "--password", secret], password: secret) }
        }
    }

    @Test func exportsLatestOrSpecificVersionWithoutOverwriting() throws {
        try withVault { file, output in
            let latest = ["export", file.path, "--latest", "--output", output.path]
            let report = try ReaderCommand.run(latest, password: secret)
            #expect(report.contains("partial"))
            let files = try FileManager.default.contentsOfDirectory(atPath: output.path)
            #expect(files.filter { $0.hasPrefix("Chat ") }.count == 4)
            let chat = output.appending(path: "Chat aaaaaaaa-0000-0000-0000-000000000000.md")
            let text = try String(contentsOf: chat, encoding: .utf8)
            #if !os(Windows)
            let mode = try FileManager.default.attributesOfItem(atPath: chat.path)[.posixPermissions] as? NSNumber
            #expect(mode?.intValue == 0o600)
            #endif
            #expect(text.contains("Café ☕"))
            #expect(text.contains("Reply 0"))
            #expect(!text.contains("First version only"))
            #expect(throws: (any Error).self) { try ReaderCommand.run(latest, password: secret) }
            let old = output.deletingLastPathComponent().appending(path: "older")
            _ = try ReaderCommand.run(["export", file.path, "--version", "bbbbbbbb-0000-0000-0000-000000000001",
                                       "--output", old.path], password: secret)
            let earlier = try String(contentsOf: old.appending(path: chat.lastPathComponent), encoding: .utf8)
            #expect(earlier.contains("First version only"))
            #expect(try String(contentsOf: chat, encoding: .utf8) == text)
        }
    }

    @Test func rejectsWrongPasswordAndCorruptionBeforeWriting() throws {
        try withVault { file, output in
            let command = ["export", file.path, "--latest", "--output", output.path]
            #expect(throws: (any Error).self) { try ReaderCommand.run(command, password: "wrong password for this fixture") }
            #expect(!FileManager.default.fileExists(atPath: output.path))
            try VaultDatabase(file, writable: true).run("UPDATE objects SET body=zeroblob(length(body))")
            #expect(throws: (any Error).self) { try ReaderCommand.run(command, password: secret) }
            #expect(throws: (any Error).self) { try ReaderCommand.run(["verify", file.path, "--all"], password: secret) }
            #expect(!FileManager.default.fileExists(atPath: output.path))
        }
    }

    @Test func rejectsUnsafeExportTargets() throws {
        try withVault { file, output in
            let parent = output.deletingLastPathComponent()
            let link = parent.appending(path: "link")
            #if !os(Windows)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: parent)
            #endif
            var targets = ["NUL", "con.txt", "../unsafe", "bad:name", "name."].map { parent.path + "/" + $0 }
            #if !os(Windows)
            targets.append(link.appending(path: "through-link").path)
            let combining = "\u{0301}nested"
            try FileManager.default.createDirectory(at: parent.appending(path: combining), withIntermediateDirectories: false)
            targets.append(link.path + "/" + combining + "/through-link")
            #endif
            for path in targets {
                #expect(throws: (any Error).self) {
                    try ReaderCommand.run(["export", file.path, "--latest", "--output", path], password: secret)
                }
            }
        }
    }

    @Test func damagedLatestRequiresExplicitChoiceOfOlderVersion() throws {
        try withVault { file, output in
            try VaultDatabase(file, writable: true).run("UPDATE versions SET summary=zeroblob(length(summary)) WHERE rowid=2")
            #expect(throws: ReaderCommand.Failure.damagedHistory) {
                try ReaderCommand.run(["export", file.path, "--latest", "--output", output.path], password: secret)
            }
            #expect(!FileManager.default.fileExists(atPath: output.path))
            let selected = try ReaderCommand.run(["export", file.path, "--version", "bbbbbbbb-0000-0000-0000-000000000001",
                                                  "--output", output.path], password: secret)
            #expect(selected.contains("4 plaintext"))
        }
    }

    private func withVault(_ test: (URL, URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "test.aivault")
        try Vector.load().populate(file)
        try test(file, dir.appending(path: "recovered"))
    }
}
