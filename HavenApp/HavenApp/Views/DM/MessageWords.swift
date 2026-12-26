import SwiftUI

/// A message's words with its custom emoji as pictures, each a line of text
/// tall, when this device already has them (`MessageEmoji`). Unlike a post's
/// (`CustomEmojiText`), one that isn't here is never fetched.
struct MessageWords: View {
    let text: AttributedString
    let emoji: [CustomEmoji]
    static let fontSize: CGFloat = 15

    @State private var pictures: [String: PlatformImage]

    init(text: AttributedString, emoji: [CustomEmoji]?) {
        self.text = text
        self.emoji = emoji ?? []
        _pictures = State(initialValue: MessageEmojiPictures.inMemory(emoji ?? []))
    }

    var body: some View {
        if emoji.isEmpty {
            Text(text)
        } else {
            words.task(id: emoji.map(\.url)) {
                let found = await MessageEmojiPictures.onDevice(emoji.filter { pictures[$0.url] == nil })
                if !found.isEmpty { pictures.merge(found) { _, new in new } }
            }
        }
    }

    private var words: Text {
        MessageEmoji.pieces(text, emoji: emoji, here: Set(pictures.keys)).reduce(Text("")) { out, piece in
            switch piece {
            case .text(let words): return out + Text(words)
            case .picture(let emoji):
                guard let picture = pictures[emoji.url] else { return out + Text(emoji.content) }
                return out + Text(Image(platformImage: picture)).baselineOffset(-3)
            }
        }
    }
}

/// Emoji pictures this device already holds: in memory, in the person's own
/// saved emoji, or in the media cache on disk. Nothing here can load one.
enum MessageEmojiPictures {
    private static let side = (MessageWords.fontSize * 1.25).rounded()
    private static let maxBytes = 2_000_000

    /// The picture at the size it is drawn.
    private static func key(_ url: URL) -> URL {
        CardThumbnailImage<EmptyView>.memoryKey(url, maxSide: side)
    }

    static func inMemory(_ emoji: [CustomEmoji]) -> [String: PlatformImage] {
        var out: [String: PlatformImage] = [:]
        for one in emoji {
            if let url = URL(string: one.url), let image = MediaCacheService.shared.cachedImage(for: key(url)) { out[one.url] = image }
        }
        return out
    }

    static func onDevice(_ emoji: [CustomEmoji]) async -> [String: PlatformImage] {
        var out: [String: PlatformImage] = [:]
        for one in emoji {
            guard !Task.isCancelled, let url = URL(string: one.url) else { continue }
            let data = await Task.detached(priority: .utility) { saved(url) }.value
            guard let data, let image = await ImageDownsampler.downsample(data: data, maxPixels: CustomEmojiText.maxPixels) else { continue }
            let small = CustomEmojiText.scaled(image, side: side)
            MediaCacheService.shared.cacheImage(small, for: key(url))
            out[one.url] = small
        }
        return out
    }

    private nonisolated static func saved(_ url: URL) -> Data? {
        let own = EmojiVaultStore.localFile(forURL: url.absoluteString).flatMap { try? Data(contentsOf: $0) }
        guard let data = own ?? MediaCacheService.shared.loadFromCache(url: url), !data.isEmpty, data.count <= maxBytes else { return nil }
        return data
    }
}
