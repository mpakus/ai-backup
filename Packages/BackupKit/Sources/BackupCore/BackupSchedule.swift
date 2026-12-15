import CryptoKit
import Foundation

public enum BackupCadence: String, Codable, CaseIterable, Sendable {
    case hourly = "Hourly", sixHours = "Every 6 hours", daily = "Daily", weekly = "Weekly"

    public var interval: TimeInterval {
        switch self {
        case .hourly: 3600
        case .sixHours: 6 * 3600
        case .daily: 24 * 3600
        case .weekly: 7 * 24 * 3600
        }
    }
}

public struct BackupSchedule: Identifiable, Codable, Sendable {
    public let id: UUID
    public let providerID: String
    public let cadence: BackupCadence
    private enum Scope: Codable, Sendable { case all, selected(Set<Data>) }
    private let scope: Scope
    public var selectedCount: Int? {
        if case .selected(let ids) = scope { return ids.count }
        return nil
    }
    public var paused = false
    public private(set) var nextRun: Date
    public private(set) var lastVerified: VaultVersion?
    public private(set) var failure: String?

    public init(providerID: String, cadence: BackupCadence, selected: [ChatCandidate]?, now: Date = Date()) {
        id = UUID()
        self.providerID = providerID
        self.cadence = cadence
        scope = selected.map { .selected(Set($0.map(Self.identity))) } ?? .all
        nextRun = now
    }

    public func isDue(at date: Date) -> Bool { !paused && nextRun <= date }

    public mutating func succeeded(_ version: VaultVersion, at date: Date = Date()) {
        lastVerified = version
        failure = nil
        nextRun = date.addingTimeInterval(cadence.interval)
    }

    public mutating func failed(_ message: String, at date: Date = Date()) {
        failure = message
        nextRun = date.addingTimeInterval(15 * 60)
    }

    public func capture(using provider: any ChatProvider, in scope: SourceScope) throws -> BackupSnapshot {
        guard providerID == provider.id else { throw BackupError.unsupported }
        let found = try provider.discover(provider.probe(scope), in: scope)
        var warnings = found.warnings
        var chats = found.chats
        if case .selected(var remaining) = self.scope {
            chats = chats.filter { remaining.remove(Self.identity($0)) != nil }
            if !remaining.isEmpty { warnings.append("\(remaining.count) scheduled chat(s) missing or moved.") }
        }
        guard !chats.isEmpty else { throw BackupError.noMessages }
        let result = try Selection.capture(chats, using: provider, in: scope, warnings: warnings)
        guard !result.chats.isEmpty else { throw BackupError.noMessages }
        return result
    }

    private static func identity(_ chat: ChatCandidate) -> Data {
        Data(SHA256.hash(data: Data((chat.id + "\0" + chat.nativeID).utf8)))
    }
}
