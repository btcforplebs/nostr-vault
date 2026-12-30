import SwiftUI

/// A side's icon, on its dock or rail button and on the flip that goes to it.
/// `size` is an SF Symbol's; the globe is drawn larger to look the same.
struct WebSideIcon: View {
    let side: WebSide
    var size: CGFloat = 20
    var weight: Font.Weight = .regular

    @ObservedObject private var configService = ConfigService.shared

    var body: some View {
        switch side {
        case .trust:
            // At 20, 26 pt draws the globe's circle at about 21.5 pt, as tall
            // as the Vault symbol; a circle reads smaller than a box of the
            // same size. It scales with Text Size like the symbols.
            let side = size * 1.3 * CGFloat(configService.config.textSizeScale)
            Image("WoTTab").renderingMode(.template).resizable().frame(width: side, height: side)
        case .relays:
            Image(systemName: "water.waves").font(.appSystem(size: size, weight: weight))
        }
    }
}
