import Foundation

/// Runs edits of one list one at a time, in the order they were asked for.
/// Each starts by reading the newest list, so two at once would both build on
/// the same one, and whichever was signed last would drop the other's change.
/// An edit that fails doesn't stop the next.
@MainActor
final class ListEditQueue {
    private var last: Task<Void, Never>?

    func run<T>(_ edit: @escaping @MainActor () async -> T) async -> T {
        let previous = last
        let task = Task { @MainActor () -> T in
            await previous?.value
            return await edit()
        }
        last = Task { _ = await task.value }
        return await task.value
    }
}
