import Foundation

/// The name@domain lookup in "Who are you on Nostr?". Only the newest one may
/// answer, and none after `cancel` (leaving the step, or changing the field):
/// a slow server's answer used to replace the account being set up by then.
@MainActor
final class SetupNameLookup {
    private var tries = SignInTries()
    private var task: Task<Void, Never>?

    func start(_ lookUp: @escaping () async throws -> String,
               done: @escaping @MainActor (Result<String, Error>) -> Void) {
        task?.cancel()
        let id = tries.begin()
        task = Task {
            let result: Result<String, Error>
            do { result = .success(try await lookUp()) } catch { result = .failure(error) }
            guard tries.isCurrent(id) else { return }
            tries.cancel()
            done(result)
        }
    }

    func cancel() {
        tries.cancel()
        task?.cancel()
    }
}
