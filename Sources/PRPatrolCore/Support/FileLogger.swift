import Foundation
import os

/// Appends redacted lines to `logs/prpatrol-YYYY-MM-DD.log`.
public actor FileLogger {
    public enum Level: String, Sendable {
        case info = "INFO"
        case warning = "WARN"
        case error = "ERROR"
    }

    private let directory: URL
    private let now: @Sendable () -> Date
    private var redactor = Redactor()
    private let system = Logger(subsystem: "dev.prpatrol.PRPatrol", category: "app")

    public init(directory: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.now = now
    }

    public func register(secret: String) {
        redactor.register(secret: secret)
    }

    public func log(_ level: Level, _ message: String) {
        let date = now()
        let clean = redactor.redact(message)
        switch level {
        case .info: system.info("\(clean, privacy: .public)")
        case .warning: system.warning("\(clean, privacy: .public)")
        case .error: system.error("\(clean, privacy: .public)")
        }

        let style = Date.ISO8601FormatStyle(timeZone: .current)
        let day = date.formatted(style.year().month().day())
        let stamp = date.formatted(style.year().month().day().time(includingFractionalSeconds: true))
        // Indent continuation lines so logged content can't pose as a new entry.
        let line = "\(stamp) \(level.rawValue) \(clean.replacingOccurrences(of: "\n", with: "\n    "))\n"

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try append(Data(line.utf8), to: directory.appending(path: "prpatrol-\(day).log"))
        } catch {
            system.error("Could not write the log file: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func append(_ data: Data, to file: URL) throws {
        let descriptor = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: data)
    }
}
