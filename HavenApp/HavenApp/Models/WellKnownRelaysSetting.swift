import Foundation

/// "Check well-known relays for messages": one setting for the whole device,
/// off by default. The engine keeps it (haven-go/extra_relays_switch.go); this
/// only shows what the engine says, and stores nothing. Android twin:
/// `WellKnownRelaysSection.kt`.
@MainActor
final class WellKnownRelaysSetting: ObservableObject {
    /// `WellKnownRelaysC`'s answer.
    struct State: Decodable, Equatable {
        var on = false
        /// False: the engine doesn't know its folder yet, and `on` means nothing.
        var ready = false
        var relays: [String] = []

        static func parse(_ json: String?) -> State? {
            json.flatMap { try? JSONDecoder().decode(State.self, from: Data($0.utf8)) }
        }
    }

    enum Words {
        static let title = "Check well-known relays for messages"
        static let notReady = "Available once your Vault has started."
        static let notSaved = "This change couldn't be saved. Try again."
        static let explained = "When you open the app, Vault also looks for your messages on these relays. They can see that this device checks messages for your account, but not what the messages say. Old-style messages show who wrote to whom."
    }

    /// Nil while the engine can't say: a switch that looks off would be a guess.
    @Published private(set) var state: State?
    @Published private(set) var saving = false
    @Published private(set) var notSaved = false

    private let read: @Sendable () -> State?
    private let set: @Sendable (Bool) -> Bool
    private let retry: UInt64

    /// `read` and `set` touch a small file: they run off the main thread.
    init(read: @escaping @Sendable () -> State?, set: @escaping @Sendable (Bool) -> Bool, retry: UInt64 = 1_000_000_000) {
        self.read = read
        self.set = set
        self.retry = retry
    }

    /// Asks until the engine is ready. Ends with the screen's task.
    func follow() async {
        while !Task.isCancelled {
            let now = await ask()
            if !saving { state = now }
            if now != nil { return }
            try? await Task.sleep(nanoseconds: retry)
        }
    }

    /// Saves `on`, then shows what the engine says, saved or not.
    func change(_ on: Bool) async {
        guard !saving, state != nil else { return }
        saving = true
        notSaved = false
        let set = set
        let saved = await Task.detached { set(on) }.value
        let now = await ask()
        state = now
        notSaved = !saved
        saving = false
        if now == nil { await follow() }
    }

    private func ask() async -> State? {
        let read = read
        let answer = await Task.detached { read() }.value
        return answer?.ready == true ? answer : nil
    }
}
