@testable import BackupCore
import Foundation
import Testing

@Suite struct ScheduleTests {
    @Test func overdueSchedulesCatchUpOncePauseAndRetryWithoutLosingHistory() throws {
        let start = Date(timeIntervalSince1970: 100)
        for cadence in BackupCadence.allCases {
            var job = BackupSchedule(providerID: "cursor", cadence: cadence, selected: nil, now: start)
            #expect(job.isDue(at: start))
            let version = VaultVersion(id: UUID(), createdAt: start, providers: ["cursor"],
                                       chats: 1, partial: true, newChunks: 2, reusedChunks: 0, reusedBytes: 0)
            job.succeeded(version, at: start)
            let due = start.addingTimeInterval(cadence.interval)
            #expect(!job.isDue(at: due.addingTimeInterval(-1)))
            #expect(job.isDue(at: due))
            job.paused = true
            let late = due.addingTimeInterval(10 * cadence.interval)
            #expect(!job.isDue(at: late))
            job = try JSONDecoder().decode(BackupSchedule.self, from: JSONEncoder().encode(job))
            job.paused = false
            #expect(job.isDue(at: late))
            job.failed("Disconnected", at: late)
            #expect(job.lastVerified == version)
            #expect(job.failure == "Disconnected")
            #expect(!job.isDue(at: late.addingTimeInterval(899)))
            let retry = late.addingTimeInterval(900)
            #expect(job.isDue(at: retry))
            job.succeeded(version, at: retry)
            #expect(job.failure == nil)
            #expect(job.nextRun == retry.addingTimeInterval(cadence.interval))
        }
    }
}
