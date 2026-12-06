import Foundation

/// Opens the Audio sheet from anywhere: the Podcasts tab and its pill, a
/// show page, and later the Post hold menu. One sheet per window root
/// (`AudioPublishSheetHost`). The kind picked last is remembered.
@MainActor
final class AudioPublishSheetState: ObservableObject {
    static let shared = AudioPublishSheetState()

    @Published var request: AudioPublishRequest?

    private static let lastKindKey = "audioPublish.lastKind"

    var lastKind: AudioPublishKind {
        get { UserDefaults.standard.string(forKey: Self.lastKindKey).flatMap(AudioPublishKind.init) ?? .song }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Self.lastKindKey) }
    }

    func open(_ kind: AudioPublishKind? = nil, show: String? = nil, newShow: Bool = false, yours: Bool = false) {
        request = AudioPublishRequest(kind: kind, show: show, newShow: newShow, yours: yours)
    }

    func close() { request = nil }
}
