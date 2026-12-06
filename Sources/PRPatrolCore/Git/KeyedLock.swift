/// Runs operations that share a key one at a time, across suspension points.
actor KeyedLock {
    private var tails: [String: Task<Void, Never>] = [:]

    func run<Value: Sendable>(_ key: String, _ body: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let previous = tails[key]
        let task = Task {
            await previous?.value
            return try await body()
        }
        tails[key] = Task { _ = try? await task.value }
        return try await task.value
    }
}
