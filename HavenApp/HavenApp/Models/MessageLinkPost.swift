import Foundation

/// An event a message links to, once this device has it (MessageLinkLoader).
struct MessageLinkPost: Equatable, Identifiable {
    let id: String
    let pubkey: String
    let kind: Int
    let createdAt: Int64
    let tags: [[String]]
    let content: String

    /// From a relay's event object; nil when a field is missing or its date is not usable.
    init?(event: [String: Any]) {
        guard let id = event["id"] as? String, let pubkey = event["pubkey"] as? String,
              let kind = event["kind"] as? Int, let createdAt = (event["created_at"] as? NSNumber)?.int64Value,
              let tags = event["tags"] as? [[String]], let content = event["content"] as? String,
              FeedEventTime.isSane(createdAt) else { return nil }
        self.init(id: id, pubkey: pubkey, kind: kind, createdAt: createdAt, tags: tags, content: content)
    }

    init(id: String, pubkey: String, kind: Int, createdAt: Int64, tags: [[String]], content: String) {
        self.id = id
        self.pubkey = pubkey
        self.kind = kind
        self.createdAt = createdAt
        self.tags = tags
        self.content = content
    }

    private func tag(_ names: String...) -> String? {
        for name in names {
            let value = tags.first { $0.count >= 2 && $0[0] == name }?[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if let value, !value.isEmpty { return String(value.prefix(300)) }
        }
        return nil
    }

    /// The card's main words: the title, else what it says.
    func title(names: [String: String] = [:]) -> String {
        if let title = tag("title", "name", "subject") { return title }
        // A shop product (30018) keeps its fields as JSON.
        if let json = try? JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any] {
            return (json["name"] as? String).map { String($0.prefix(300)) } ?? MessageLinks.label(kind: kind)
        }
        let words = MessagePreview.text(String(content.prefix(600)), names: names)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.isEmpty ? MessageLinks.label(kind: kind) : words
    }

    /// The line under it, when the post has one.
    var detail: String? {
        if let price = tags.first(where: { $0.count >= 3 && $0[0] == "price" }) {
            return String("\(price[1]) \(price[2])".prefix(60))
        }
        if MessageLinks.label(kind: kind) == "Song", let artist = tag("artist", "creator") { return artist }
        guard tag("title", "name", "subject") != nil else { return nil }
        return tag("summary", "description", "about")
    }

    /// Its cover, shown only when this device already has it. None for a post behind a content warning.
    var cover: URL? {
        guard !tags.contains(where: { $0.first == "content-warning" }) else { return nil }
        if let raw = tag("image", "thumb", "picture"), let url = URL(string: raw) { return url }
        return DMAttachment.split(String(content.prefix(4000))).images.first
    }
}
