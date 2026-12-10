import Darwin
import Foundation
import Testing
@testable import PRPatrolCore

/// What a crash leaves running, and what the next start ends. The test process stands in for the app: a journal entry
/// whose owner is no longer running is what a crash leaves behind.
@Suite(.serialized) struct ProcessJournalTests {
    private func alive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

    /// A process that has already exited, so that its pid names nothing running.
    private func deadOwner() async throws -> ProcessJournal.Identity {
        // Its identity is read while it still runs: a process that exits at once can be gone before it is asked.
        let finished = try SystemProcessRunner().spawn(ProcessSpec(executable: "/bin/sleep", arguments: ["600"])) { _, _ in }
        let identity = try #require(ProcessJournal.identity(of: finished.pid))
        finished.terminate(grace: .seconds(1))
        _ = await finished.wait()
        // Reaped, so the kernel no longer has it.
        for _ in 0..<50 where ProcessJournal.identity(of: identity.pid) != nil { try await Task.sleep(for: .milliseconds(20)) }
        return identity
    }

    private func rewrite(_ file: URL, owner: ProcessJournal.Identity) throws {
        var entry = try JSONDecoder().decode(ProcessJournal.Entry.self, from: Data(contentsOf: file))
        entry.owner = owner
        try JSONEncoder().encode(entry).write(to: file)
    }

    private func journaledSleep(in directory: URL) throws -> (SpawnedProcess, entry: URL) {
        ProcessJournal.keep(in: directory)
        let process = try SystemProcessRunner().spawn(ProcessSpec(executable: "/bin/sleep", arguments: ["600"]), journaled: true) { _, _ in }
        // Others running at the same time may be journaled here too, so it is found by its own pid.
        return (process, directory.appending(path: "\(getpid()).\(process.pid)"))
    }

    @Test func anAgentWhoseOwnerCrashedIsEndedAtTheNextStart() async throws {
        let temporary = try TemporaryDirectory()
        let directory = temporary.path("running")
        let (process, entry) = try journaledSleep(in: directory)
        #expect(alive(process.pid))
        try rewrite(entry, owner: try await deadOwner())

        let reaped = await ProcessJournal.reapOrphans(in: directory, grace: .seconds(2))
        #expect(reaped.contains(process.pid))
        #expect(await process.wait() == 128 + SIGTERM)
        #expect(!FileManager.default.fileExists(atPath: entry.path))
    }

    @Test func anAgentOfAPRPatrolThatIsStillRunningIsLeftAlone() async throws {
        let temporary = try TemporaryDirectory()
        let directory = temporary.path("running")
        let (process, entry) = try journaledSleep(in: directory)
        defer { process.terminate(grace: .seconds(1)) }

        #expect(!(await ProcessJournal.reapOrphans(in: directory, grace: .seconds(1))).contains(process.pid))
        #expect(alive(process.pid))
        #expect(FileManager.default.fileExists(atPath: entry.path))
    }

    @Test func aProcessThatTookOverTheLeadersPidIsNotEnded() async throws {
        let temporary = try TemporaryDirectory()
        let directory = temporary.path("running")
        let (process, entry) = try journaledSleep(in: directory)
        defer { process.terminate(grace: .seconds(1)) }
        try rewrite(entry, owner: try await deadOwner())
        // The entry says the leader started at another time: the pid has been reused since.
        var written = try JSONDecoder().decode(ProcessJournal.Entry.self, from: Data(contentsOf: entry))
        written.leader.start -= 1_000_000
        try JSONEncoder().encode(written).write(to: entry)

        #expect(!(await ProcessJournal.reapOrphans(in: directory, grace: .seconds(1))).contains(process.pid))
        #expect(alive(process.pid))
        #expect(!FileManager.default.fileExists(atPath: entry.path))
    }

    @Test func anAgentThatEndedOnItsOwnLeavesNothingBehind() async throws {
        let temporary = try TemporaryDirectory()
        let directory = temporary.path("running")
        ProcessJournal.keep(in: directory)
        let process = try SystemProcessRunner().spawn(ProcessSpec(executable: "/usr/bin/true"), journaled: true) { _, _ in }
        _ = await process.wait()
        let entry = directory.appending(path: "\(getpid()).\(process.pid)")
        for _ in 0..<50 where FileManager.default.fileExists(atPath: entry.path) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!FileManager.default.fileExists(atPath: entry.path))
    }

    @Test func anEntryThatCannotBeReadIsCleared() async throws {
        let temporary = try TemporaryDirectory()
        let directory = temporary.path("running")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: directory.appending(path: "1.2"))
        #expect(await ProcessJournal.reapOrphans(in: directory, grace: .seconds(1)).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }
}
