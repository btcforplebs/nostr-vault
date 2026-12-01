import Combine
import Foundation

/// The Audio feed's two tabs. Music is the Wavlake browser that used to be
/// the whole Music feed; Podcasts comes in later steps of the Audio plan.
enum AudioTab: String, CaseIterable, Identifiable {
    case music
    case podcasts

    var id: String { rawValue }

    var title: String {
        switch self {
        case .music: return "Music"
        case .podcasts: return "Podcasts"
        }
    }
}

/// Which Audio tab is showing. Shared so the toolbar shows Music's controls
/// only on the Music tab, and so opening an artist or album from the player
/// brings the Music tab forward. Remembered across launches.
final class AudioTabState: ObservableObject {
    static let shared = AudioTabState()
    static let storageKey = "audio.tab"

    @Published var tab: AudioTab {
        didSet { UserDefaults.standard.set(tab.rawValue, forKey: Self.storageKey) }
    }

    private init() {
        tab = UserDefaults.standard.string(forKey: Self.storageKey).flatMap(AudioTab.init(rawValue:)) ?? .music
    }
}
