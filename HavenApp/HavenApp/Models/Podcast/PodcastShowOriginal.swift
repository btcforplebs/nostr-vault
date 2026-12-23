import Foundation

/// A show already out, as its own key signed it, plus what the edit form
/// showed when it opened. A save starts from these events and changes only
/// what was edited: category lists, language, co-hosts, more websites, the
/// guid, tags we don't know and the show key's own profile all stay
/// (NV_HIDDEN_BUG_HUNT_APPLE_PAGES 15). Kept in the draft, so a save tried
/// again later still knows what was edited.
struct PodcastShowOriginal: Codable, Equatable, Sendable {
    /// What the form edits. Empty = not set.
    struct Fields: Codable, Equatable, Sendable {
        var title = ""
        var description = ""
        var image = ""
        var website = ""
        var category = ""
    }

    /// The show key's kind 0.
    struct Profile: Codable, Equatable, Sendable {
        var content: String
        var tags: [[String]]
    }

    /// The newest 10154.
    var tags: [[String]]
    var content: String
    /// nil: "as me" (the owner's profile is never touched), or the key has none.
    var profile: Profile?
    var opened: Fields

    init(tags: [[String]], content: String, profile: Profile? = nil) {
        self.tags = tags
        self.content = content
        self.profile = profile
        opened = Self.fields(tags: tags, content: content)
    }

    /// The show's NIP-73 id, empty when it never had one: an edit doesn't add one.
    var guid: String {
        PodcastID.all(inTags: tags).lazy.compactMap { if case .show(let g) = $0.id { return g } else { return nil } }.first ?? ""
    }

    static func fields(tags: [[String]], content: String) -> Fields {
        Fields(title: value(tags, "title") ?? value(tags, "name") ?? "",
               description: value(tags, "description") ?? content, image: value(tags, "image") ?? "",
               website: value(tags, "website") ?? "", category: value(tags, "t") ?? "")
    }

    static func fields(_ s: PodcastEventBuilder.Show) -> Fields {
        Fields(title: s.title, description: s.description, image: s.image ?? "",
               website: s.websites.first ?? "", category: s.categories.first ?? "")
    }

    /// The form for an unfinished edit (`draft`) of this show. A draft saved
    /// before drafts carried the original lost fields to the old form, so
    /// its blanks are not edits.
    func resuming(_ draft: PodcastEventBuilder.Show) -> (original: PodcastShowOriginal, fields: Fields) {
        var next = self
        var form = opened
        let typed = Self.fields(draft), before = draft.original?.opened
        for k in [\Fields.title, \.description, \.image, \.website, \.category] {
            let was = before?[keyPath: k] ?? ""
            // Not edited then: not an edit now, even if the show changed since.
            guard Self.trim(typed[keyPath: k]) != Self.trim(was) else { continue }
            form[keyPath: k] = typed[keyPath: k]
            if before != nil { next.opened[keyPath: k] = was }
        }
        return (next, form)
    }

    // MARK: - Saving

    func showTemplate(_ s: PodcastEventBuilder.Show) -> AudioEventTemplate {
        let now = Self.fields(s)
        var tags = self.tags, content = self.content
        if changed(now, \.title) {
            Self.setOne(&tags, Self.value(tags, "title") == nil && Self.value(tags, "name") != nil ? "name" : "title", now.title)
            if let i = tags.firstIndex(where: { $0 == ["alt", "Podcast: \(opened.title)"] }) { tags[i][1] = "Podcast: \(now.title)" }
        }
        if changed(now, \.image) { Self.setOne(&tags, "image", now.image) }
        if changed(now, \.description) {
            if Self.value(tags, "description") == nil, !content.isEmpty {
                content = now.description
            } else {
                Self.setOne(&tags, "description", now.description)
            }
        }
        if changed(now, \.website) { Self.setFirst(&tags, "website", old: opened.website, new: now.website) }
        if changed(now, \.category) { Self.setFirst(&tags, "t", old: opened.category, new: now.category.lowercased()) }
        return AudioEventTemplate(kind: PodcastDiscoveryKind.nativeShow, content: content, tags: tags)
    }

    /// The show key's kind 0 with only the edited fields changed. nil when
    /// there is none to keep.
    func profileTemplate(_ s: PodcastEventBuilder.Show) -> AudioEventTemplate? {
        guard let profile else { return nil }
        let now = Self.fields(s)
        let same = AudioEventTemplate(kind: 0, content: profile.content, tags: profile.tags)
        var edits: [(key: String, value: String)] = []
        if changed(now, \.title) { edits.append(("name", now.title)) }
        if changed(now, \.description) { edits.append(("about", now.description)) }
        if changed(now, \.image) { edits.append(("picture", now.image)) }
        if changed(now, \.website) { edits.append(("website", now.website)) }
        guard !edits.isEmpty,
              var body = (try? JSONSerialization.jsonObject(with: Data(profile.content.utf8))) as? [String: Any] else { return same }
        if changed(now, \.title) {
            for key in ["display_name", "displayName"] where (body[key] as? String).map(Self.trim) == Self.trim(opened.title) {
                body[key] = now.title
            }
        }
        for e in edits { body[e.key] = e.value.isEmpty ? nil : e.value }
        guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else { return same }
        return AudioEventTemplate(kind: 0, content: text, tags: profile.tags)
    }

    private func changed(_ now: Fields, _ k: KeyPath<Fields, String>) -> Bool {
        Self.trim(now[keyPath: k]) != Self.trim(opened[keyPath: k])
    }

    // MARK: - Tags

    /// A tag a show has once: its first value is replaced, anything after it stays.
    private static func setOne(_ tags: inout [[String]], _ name: String, _ new: String) {
        setFirst(&tags, name, old: value(tags, name) ?? "", new: new)
    }

    /// One of several (`website`, `t`): the one the form showed is replaced
    /// or, when emptied, removed. The others stay.
    private static func setFirst(_ tags: inout [[String]], _ name: String, old: String, new: String) {
        let at = tags.firstIndex { $0.count >= 2 && $0[0] == name && !old.isEmpty && trim($0[1]) == trim(old) }
        let there = !new.isEmpty && tags.contains { $0.count >= 2 && $0[0] == name && trim($0[1]) == trim(new) }
        switch (at, new.isEmpty || there) {
        case (let i?, true): tags.remove(at: i)
        case (let i?, false): tags[i][1] = new
        case (nil, true): break
        case (nil, false): tags.append([name, new])
        }
    }

    private static func value(_ tags: [[String]], _ name: String) -> String? {
        tags.first { $0.count >= 2 && $0[0] == name && !$0[1].isEmpty }?[1]
    }

    private static func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
}
