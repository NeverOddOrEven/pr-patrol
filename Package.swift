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
        // Pinned to the revision the render check's corpus was measured with: GitHub doesn't publish its parser version.
        .package(url: "https://github.com/swiftlang/swift-cmark.git", revision: "437611671145d47e6d9679761b8a5987766f4ae5"),
    ],
    targets: [
        .target(name: "PRPatrolCore", dependencies: [
            "Yams", .product(name: "GRDB", package: "GRDB.swift"),
            .product(name: "cmark-gfm", package: "swift-cmark"),
            .product(name: "cmark-gfm-extensions", package: "swift-cmark"),
        ]),
        .executableTarget(
            name: "PRPatrol",
            dependencies: ["PRPatrolCore", "SwiftTerm"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .executableTarget(name: "VerifyAgents", dependencies: ["PRPatrolCore"]),
        .executableTarget(name: "CrashProbe", dependencies: ["PRPatrolCore"]),
        .testTarget(name: "PRPatrolCoreTests", dependencies: [
            "PRPatrolCore", .product(name: "cmark-gfm", package: "swift-cmark"),
        ]),
    ]
)
