import Foundation

/// The first profile of an account made in setup. The name goes out straight
/// away and the photo follows once it is uploaded: they used to go together,
/// so an app closed during the upload lost the name too, and a photo that
/// didn't upload was dropped without a word.
@MainActor
struct NewAccountProfile {
    /// Uploads the photo and gives its public link.
    var upload: (Data) async throws -> URL
    /// The account's newest profile content, when a relay has one.
    var latest: () async -> String?
    /// Signs and sends a profile; when it is dated, or nil if it didn't go.
    var send: ([String: Any]) async -> Int64?
    var photoFailed: () -> Void
    var now: () -> Int64 = { Int64(Date().timeIntervalSince1970) }

    func publish(name: String, photo: Data?) async {
        var profile: [String: Any] = [:]
        if !name.isEmpty {
            profile[ProfileMetadataMerge.name] = name
            profile[ProfileMetadataMerge.displayName] = name
        }
        let first = profile.isEmpty ? nil : await send(profile)
        guard let photo else { return }
        guard let link = try? await upload(photo) else { return photoFailed() }

        // The profile may have been edited during the upload: only the photo
        // is added, and never over one picked since.
        let newest = ProfileMetadataMerge.parseContent(await latest())
        if !newest.isEmpty { profile = newest }
        guard (profile[ProfileMetadataMerge.picture] as? String ?? "").isEmpty else { return }
        profile[ProfileMetadataMerge.picture] = link.absoluteString
        // Of two profiles dated the same second, relays may keep the first.
        if let first { while now() <= first { try? await Task.sleep(nanoseconds: 200_000_000) } }
        if await send(profile) == nil { photoFailed() }
    }
}
