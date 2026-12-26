import SwiftUI

extension FipsPreviewStore {
    static let shared = FipsPreviewStore(
        reader: .live,
        wantsPicture: { MediaPolicy.loadsDecor(lowData: LightMediaMode.shared.lowData) },
        decode: { await ImageDownsampler.downsample(data: $0, maxDimension: 72).map(Image.init(platformImage:)) }
    )
}

extension FipsLinkPreview {
    static let live = FipsLinkPreview(
        enabled: { LinkPreviewSettings.isEnabled },
        nodeBlock: { await nodeBlockNow() }
    )

    /// Asks FIPS Node for a fresh proof, as the mesh browser does before a page.
    @MainActor
    private static func nodeBlockNow() async -> String? {
        #if os(iOS)
        let presence = await FipsNodeLink.shared.presence()
        #else
        let presence = FipsNodePresence.of(installed: true, link: await FipsNodeLink.shared.refresh())
        #endif
        return await block(for: presence)
    }
}
