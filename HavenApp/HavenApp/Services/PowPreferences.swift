import Foundation

/// Proof of work (NIP-13) for posts. Reactions and private messages are never mined.
@MainActor
class PowPreferences: ObservableObject {
    static let shared = PowPreferences()

    nonisolated static let minDifficulty = 8
    nonisolated static let maxDifficulty = 32

    private struct Keys {
        static let noteEnabled = "pow_note_enabled"
        static let noteDifficulty = "pow_note_difficulty"
        /// Saved by versions that also mined reactions and private messages.
        static let retired = ["pow_reaction_enabled", "pow_reaction_difficulty", "pow_dm_enabled", "pow_dm_difficulty"]
    }

    nonisolated private static let clearRetiredOnce: Void = removeRetiredValues(from: .standard)

    nonisolated static func removeRetiredValues(from defaults: UserDefaults) {
        Keys.retired.forEach(defaults.removeObject(forKey:))
    }

    @Published var notePowEnabled: Bool {
        didSet { UserDefaults.standard.set(notePowEnabled, forKey: Keys.noteEnabled) }
    }
    @Published var noteDifficulty: Int {
        didSet {
            let clamped = Self.clamp(noteDifficulty)
            if clamped != noteDifficulty { noteDifficulty = clamped; return }
            UserDefaults.standard.set(noteDifficulty, forKey: Keys.noteDifficulty)
        }
    }

    private init() {
        Self.clearRetiredOnce
        let d = UserDefaults.standard
        self.notePowEnabled = d.object(forKey: Keys.noteEnabled) as? Bool ?? true
        self.noteDifficulty = Self.clamp(d.object(forKey: Keys.noteDifficulty) as? Int ?? 16)
    }

    nonisolated private static func clamp(_ n: Int) -> Int {
        max(minDifficulty, min(maxDifficulty, n))
    }

    /// Thread-safe snapshot for background use (reads UserDefaults directly).
    nonisolated static func snapshot() -> Snapshot {
        clearRetiredOnce
        let d = UserDefaults.standard
        return Snapshot(
            noteEnabled: d.object(forKey: Keys.noteEnabled) as? Bool ?? true,
            noteDifficulty: clamp(d.object(forKey: Keys.noteDifficulty) as? Int ?? 16)
        )
    }

    struct Snapshot: Sendable {
        let noteEnabled: Bool
        let noteDifficulty: Int
    }
}
