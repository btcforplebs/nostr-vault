import Foundation

/// A show's details until it is out, per owner and show, so a show left at
/// the copy step can be finished later.
@MainActor
enum ShowDraftStore {
    private static func key(_ show: String, _ owner: String) -> String {
        "showDraft." + ShowKeyRules.keychainAccount(owner: owner, show: show)
    }

    static func draft(show: String, owner: String) -> PodcastEventBuilder.Show? {
        UserDefaults.standard.data(forKey: key(show, owner))
            .flatMap { try? JSONDecoder().decode(PodcastEventBuilder.Show.self, from: $0) }
    }

    static func save(_ s: PodcastEventBuilder.Show, show: String, owner: String) {
        if let data = try? JSONEncoder().encode(s) { UserDefaults.standard.set(data, forKey: key(show, owner)) }
    }

    static func clear(show: String, owner: String) {
        UserDefaults.standard.removeObject(forKey: key(show, owner))
    }
}
