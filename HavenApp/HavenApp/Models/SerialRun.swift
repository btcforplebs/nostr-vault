import Foundation

/// Runs one piece of work at a time, in the order asked: each waits for the
/// one asked before it to finish. For a read-modify-write of one list, so
/// two quick changes don't both build on the same old copy (V-A5: two quick
/// Adds in Find emoji sets kept only one).
@MainActor
final class SerialRun {
    private var tail: Task<Void, Never>?

    func run<T>(_ work: @escaping @MainActor () async -> T) async -> T {
        let previous = tail
        let task = Task { @MainActor () -> T in
            await previous?.value
            return await work()
        }
        tail = Task { @MainActor in _ = await task.value }
        return await task.value
    }
}
