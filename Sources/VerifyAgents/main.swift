import Foundation
import PRPatrolCore

let usage = """
usage: VerifyAgents [--home <path>] [--output <file>] [--no-sessions] [claude|cursor|copilot ...]
Records each installed agent CLI's version, help text and model list, and, unless --no-sessions,
runs two very short real sessions per agent in empty temporary folders.
"""

var arguments = Array(CommandLine.arguments.dropFirst())
var home = AppPaths.defaultRoot
var output = URL(filePath: "build/verify-agents-report.md")
var sessions = true
var kinds: [AgentKind] = []

while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    switch argument {
    case "--home" where !arguments.isEmpty: home = URL(filePath: arguments.removeFirst(), directoryHint: .isDirectory)
    case "--output" where !arguments.isEmpty: output = URL(filePath: arguments.removeFirst())
    case "--no-sessions": sessions = false
    default:
        guard let kind = AgentKind(rawValue: argument) else {
            print(usage)
            exit(argument == "--help" ? 0 : 2)
        }
        kinds.append(kind)
    }
}
if kinds.isEmpty { kinds = AgentKind.allCases }

// Reads the app's settings for binary overrides and models, without creating anything.
var config = Config()
let paths = AppPaths(root: home)
if let text = try? String(contentsOf: paths.configFile, encoding: .utf8) {
    do {
        config = try ConfigCodec.decode(text)
    } catch {
        print("Ignoring \(paths.configFile.path): \(error.localizedDescription)")
    }
}

let shell = LoginShell()
let verification = AgentVerification(discovery: AgentDiscovery(shell: shell), shell: shell)
var report = """
# PR Patrol agent verification

\(Date().formatted(.iso8601)) · macOS \(ProcessInfo.processInfo.operatingSystemVersionString)

This file holds raw CLI output. Check it for account details before sharing it.


"""
for kind in kinds {
    print("Checking \(kind.rawValue)…")
    report += await verification.report(kind, config: config, sessions: sessions)
}
try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
try Data(report.utf8).write(to: output)
print("Wrote \(output.path)")
for line in report.split(separator: "\n") where line.hasPrefix("## ") || line.hasPrefix("**") || line.hasPrefix("Not usable") || line.hasPrefix("- ") && line.contains(": `") {
    print(line)
}
