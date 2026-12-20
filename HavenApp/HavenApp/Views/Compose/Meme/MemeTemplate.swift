import Foundation

/// A picture a meme is written on: one of Imgflip's top 100 templates, or a
/// GIF picked from the GIF search (which stays animated).
struct MemeTemplate: Identifiable, Hashable {
    let id: String
    let name: String
    /// The image the editor opens on. For a GIF this is its small still, so
    /// the editor shows something at once while the GIF itself loads.
    let imageURL: URL
    /// The animated original, for a GIF; nil for a still template. Fetched
    /// only once the GIF is picked, through `NostrBuildGifService.download`.
    var animationURL: URL? = nil
    /// What the picker grid shows. Imgflip has no thumbnails, so it is the
    /// same image; a GIF uses its small still.
    let thumbnailURL: URL
    /// Width / height, so the grid holds each cell's shape before it loads.
    let aspectRatio: Double
    /// How many text boxes the template was made for (Imgflip's `box_count`).
    /// The editor starts with this many, at most three.
    let boxCount: Int
}

/// Imgflip's free list of the 100 most-captioned templates
/// (`api.imgflip.com/get_memes`). Fetched once per launch and filtered on the
/// device: the paid search API is never called.
enum ImgflipTemplates {
    static let endpoint = URL(string: "https://api.imgflip.com/get_memes")!

    enum FetchError: LocalizedError {
        case unavailable
        var errorDescription: String? { "Couldn't load meme templates. Check your connection and try again." }
    }

    @MainActor private static var cached: [MemeTemplate]?

    @MainActor
    static func top100() async throws -> [MemeTemplate] {
        if let cached { return cached }
        var request = URLRequest(url: endpoint)
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw FetchError.unavailable
        }
        let templates = try decode(data)
        cached = templates
        return templates
    }

    static func decode(_ data: Data) throws -> [MemeTemplate] {
        struct Body: Decodable {
            struct Payload: Decodable { let memes: [Meme] }
            struct Meme: Decodable {
                let id: String
                let name: String
                let url: String
                let width: Int
                let height: Int
                let box_count: Int?
            }
            let success: Bool
            let data: Payload?
        }
        let body = try JSONDecoder().decode(Body.self, from: data)
        guard body.success, let memes = body.data?.memes else { throw FetchError.unavailable }
        return memes.compactMap { meme in
            // Only Imgflip's own image host, and only over https.
            guard let url = URL(string: meme.url), url.scheme == "https",
                  url.host?.hasSuffix("imgflip.com") == true,
                  meme.width > 0, meme.height > 0 else { return nil }
            return MemeTemplate(
                id: "imgflip:\(meme.id)",
                name: meme.name,
                imageURL: url,
                thumbnailURL: url,
                aspectRatio: Double(meme.width) / Double(meme.height),
                boxCount: max(1, meme.box_count ?? 2)
            )
        }
    }

    /// On-device filter: every typed word has to appear in the name.
    static func filter(_ templates: [MemeTemplate], query: String) -> [MemeTemplate] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return templates }
        return templates.filter { template in
            let name = template.name.lowercased()
            return words.allSatisfy { name.contains($0) }
        }
    }
}

extension MemeTemplate {
    /// A GIF from the GIF search. The editor opens on the small still and
    /// downloads the full GIF only once it is picked, to animate and export.
    init(gif: NostrBuildGif) {
        id = "gif:\(gif.id)"
        name = gif.title.isEmpty ? "GIF" : gif.title
        imageURL = gif.stillURL ?? gif.previewURL
        animationURL = gif.url
        thumbnailURL = gif.stillURL ?? gif.previewURL
        aspectRatio = gif.aspectRatio > 0.05 ? gif.aspectRatio : 1
        boxCount = 2
    }
}
