import Darwin
import Foundation
import Synchronization

/// Notes each agent PR Patrol starts in a file of its own, so that one a crash left running can be ended at the next
/// start. A process group outlives the app that made it, and only a clean quit ends them (`ProcessGroup.killAll`).
///
/// A process is told by its pid together with the kernel's record of when it started, because pids are reused.
public enum ProcessJournal {
    struct Identity: Codable, Equatable {
        var pid: Int32
        /// Microseconds since 1970, as the kernel recorded the process starting.
        var start: Int64
    }

    struct Entry: Codable, Equatable {
        var owner: Identity
        var leader: Identity
    }

    private static let directory = Mutex<URL?>(nil)

    /// Starts keeping the journal in `directory`.
    public static func keep(in directory: URL) {
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        self.directory.withLock { $0 = directory }
    }

    static func identity(of pid: pid_t) -> Identity? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Identity(pid: pid, start: Int64(info.pbi_start_tvsec) * 1_000_000 + Int64(info.pbi_start_tvusec))
    }

    private static func file(in directory: URL, owner: pid_t, leader: pid_t) -> URL {
        directory.appending(path: "\(owner).\(leader)", directoryHint: .notDirectory)
    }

    /// Records a process that leads its own group, which is running now.
    static func note(leader: pid_t) {
        guard let directory = directory.withLock({ $0 }),
              let owner = identity(of: getpid()), let leader = identity(of: leader),
              let data = try? JSONEncoder().encode(Entry(owner: owner, leader: leader))
        else { return }
        try? data.write(to: file(in: directory, owner: owner.pid, leader: leader.pid), options: .atomic)
    }

    static func forget(leader: pid_t) {
        guard let directory = directory.withLock({ $0 }) else { return }
        try? FileManager.default.removeItem(at: file(in: directory, owner: getpid(), leader: leader))
    }

    /// Ends the groups that a PR Patrol which is no longer running started and left running, and clears what was kept
    /// of them. A group whose leader has since gone, or whose pid another process now has, is left alone, as is
    /// anything a PR Patrol that is still running started.
    /// - Returns: The leaders it ended.
    @discardableResult
    public static func reapOrphans(in directory: URL, grace: Duration = .seconds(5)) async -> [pid_t] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var ending: [Task<Void, Never>] = []
        var reaped: [pid_t] = []
        for file in files {
            guard let data = try? Data(contentsOf: file), let entry = try? JSONDecoder().decode(Entry.self, from: data) else {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            // Its owner is still running: the process is not an orphan.
            if identity(of: entry.owner.pid) == entry.owner { continue }
            if identity(of: entry.leader.pid) == entry.leader {
                ending.append(ProcessGroup.end(entry.leader.pid, grace: grace))
                reaped.append(entry.leader.pid)
            }
            try? FileManager.default.removeItem(at: file)
        }
        for task in ending { await task.value }
        return reaped
    }
}
