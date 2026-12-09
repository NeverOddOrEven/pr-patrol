// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PRPatrol",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", from: "6.0.0"),
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
        // Pinned: 1.99 makes LocalProcessTerminalView.dataReceived (the transcript hook)
        // unavailable. Building needs Xcode's Metal Toolchain component.
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.21.0"),
    ],
    targets: [
        .target(name: "PRPatrolCore", dependencies: ["Yams", .product(name: "GRDB", package: "GRDB.swift")]),
        .executableTarget(
            name: "PRPatrol",
            dependencies: ["PRPatrolCore", "SwiftTerm"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .executableTarget(name: "VerifyAgents", dependencies: ["PRPatrolCore"]),
        .executableTarget(name: "CrashProbe", dependencies: ["PRPatrolCore"]),
        .testTarget(name: "PRPatrolCoreTests", dependencies: ["PRPatrolCore"]),
    ]
)
