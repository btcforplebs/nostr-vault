import SwiftUI

/// The relays' pictures as small circles for the relay menu: a menu draws
/// only ready images. Loaded while the Groups feed is open, from memory or
/// the picture store when they are there.
@MainActor
final class GroupsFeedRelayIcons: ObservableObject {
    static let shared = GroupsFeedRelayIcons()

    @Published private(set) var icons: [URL: Image] = [:]
    private var tried = Set<URL>()
    private static let side: CGFloat = 26

    func load(_ urls: [URL]) async {
        for url in urls where tried.insert(url).inserted {
            let request = MediaEngine.Request(url: url, purpose: .grid, points: Double(Self.side))
            guard let picture = try? await MediaEngine.shared.image(request, lowData: LightMediaMode.shared.lowData) else {
                tried.remove(url)
                if Task.isCancelled { return }
                continue
            }
            if let round = Self.round(picture) { icons[url] = round }
        }
    }

    private static func round(_ picture: PlatformImage) -> Image? {
        let view = Image(platformImage: picture).resizable().scaledToFill()
            .frame(width: side, height: side).clipShape(Circle())
        let renderer = ImageRenderer(content: view)
        renderer.scale = MediaEngine.screenScale
        #if os(macOS)
        return renderer.nsImage.map { Image(nsImage: $0) }
        #else
        return renderer.uiImage.map { Image(uiImage: $0.withRenderingMode(.alwaysOriginal)) }
        #endif
    }
}
