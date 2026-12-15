import Foundation

public enum Selection {
    public static func capture(_ selected: [ChatCandidate], using provider: any ChatProvider,
                               in scope: SourceScope, warnings: [String] = []) throws -> BackupSnapshot {
        try provider.captureSelection(selected, in: scope, warnings: warnings)
    }

    public static func capture(_ selected: [ChatCandidate], warnings: [String],
                               reading: (ChatCandidate) throws -> CapturedChat) throws -> BackupSnapshot {
        var chats: [CapturedChat] = []
        var skipped: [String] = []
        var remainingSource = Manifest.sourceLimit
        var remainingText = 128 * 1024 * 1024
        var remainingEntries = Manifest.entryLimit - 1
        for chat in selected {
            try Task.checkCancellation()
            do {
                let capture = try reading(chat)
                let sourceBytes = capture.source.reduce(0) { $0 + $1.bytes.count }
                let textBytes = capture.messages.reduce(0) { $0 + $1.text.utf8.count }
                guard sourceBytes <= remainingSource, textBytes <= remainingText,
                      capture.source.count < remainingEntries else { throw BackupError.limit }
                remainingSource -= sourceBytes
                remainingText -= textBytes
                remainingEntries -= 1 + capture.source.count
                chats.append(capture)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                skipped.append("\(chat.title) (\(chat.project)) — \(error.localizedDescription)")
            }
        }
        return BackupSnapshot(chats: chats, skipped: skipped, warnings: warnings)
    }
}
