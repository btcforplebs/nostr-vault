import Foundation

/// The rules behind the publish screens (F4 design §5 P2-A), pure so tests
/// pin them and the Android screens (`ui/screens/podcasts/publish/`) copy
/// the same cases and words.
enum ShowPublishFlow {
    // MARK: - New show steps

    /// New show: details, then a safe copy of the new key (Tron M2: the
    /// signer refuses 10154/54/0 until there is one), then publish.
    enum Step: Equatable {
        case details
        case keepCopy
        case publishing
        case done
    }

    /// Where a new show goes after "Create": straight to publishing when
    /// the key already has a safe copy, else to the copy step.
    static func afterCreate(isSafe: Bool) -> Step { isSafe ? .publishing : .keepCopy }

    // MARK: - Fields

    /// Why the show can't be saved yet, or nil.
    static func showProblem(title: String, image: String?, website: String?) -> String? {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Give the show a name." }
        if let image, !image.isEmpty, !isHTTPS(image) { return "The cover must be an https link." }
        if let website, !website.isEmpty, !isHTTPS(website) { return "The website must be an https link." }
        return nil
    }

    /// Why the episode can't go out yet, or nil.
    static func episodeProblem(title: String, hasFile: Bool, uploaded: Bool) -> String? {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Give the episode a title." }
        if !hasFile { return "Pick an audio file." }
        if !uploaded { return "Waiting for a public server to take the file." }
        return nil
    }

    static func isHTTPS(_ s: String) -> Bool {
        guard let u = URL(string: s.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return u.scheme?.lowercased() == "https" && u.host?.isEmpty == false
    }

    // MARK: - Remove show (§2c, Tron S6)

    static let removeTitle = "Remove this show?"
    static let removeBody = """
        It comes off your list of shows, so apps stop showing you as its host. \
        Nostr can't take a key back: anyone who has this show's key can still post as the show. \
        The key stays on this device and in your Vault backup; nothing is deleted.
        """

    /// The owner list with `show` taken out.
    static func removing(_ show: String, from list: [String]) -> [String] {
        let s = show.lowercased()
        return list.map { $0.lowercased() }.filter { $0 != s }
    }

    // MARK: - Theft alarm (Tron S4)

    static func theftLine(count: Int, show: String) -> String? {
        guard count > 0 else { return nil }
        let what = count == 1 ? "an event" : "\(count) events"
        return "Someone else is posting as \(show): \(what) that none of your devices signed. Your show's key may have leaked."
    }

    // MARK: - Editing keeps the guid

    /// The guid an edit keeps, or a new one for a new show.
    static func guid(existing: String?) -> String {
        if let existing, !existing.isEmpty { return existing }
        return PodcastEventBuilder.newGUID()
    }
}
