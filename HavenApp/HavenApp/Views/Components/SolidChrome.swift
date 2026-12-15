import SwiftUI

/// Settings › Appearance › Solid Buttons (Logen 2026-12-15). On, the app's
/// chrome (top and bottom bars, floating buttons, pills, the app's own menus)
/// drops Liquid Glass for an opaque fill with a crisp edge, readable on black
/// and on photos in both modes. Off (the default) leaves the glass as it was.
///
/// One switch for every glass spot: `applyGlassCapsule` / `Circle` / `Rect`,
/// `macGlass`, `macGlassButton` and the author quick menu all draw through
/// `solidChrome` / `SolidChromeSwitch`. Its own small observable rather than
/// `ConfigService`, so the bars only redraw when this switch flips, not on
/// every config save.
@MainActor
final class SolidChrome: ObservableObject {
    static let shared = SolidChrome()

    @Published private(set) var isOn: Bool

    private init() {
        isOn = ConfigService.shared.config.solidButtons
    }

    /// Saves the choice and redraws the chrome.
    func set(_ on: Bool) {
        let config = ConfigService.shared
        if config.config.solidButtons != on {
            config.config.solidButtons = on
            config.save()
        }
        if isOn != on { isOn = on }
    }

    // MARK: - The solid look

    /// Opaque, a step above the page in both modes: white on Light's paper,
    /// a lifted grey on black.
    static let fill = Color(lightHex: 0xFFFFFF, darkHex: 0x2A2A2D)
    /// A crisp 1 pt edge, so the shape holds on a photo or a page of its own colour.
    static let edge = Color(lightHex: 0x1C1C1E, darkHex: 0xFFFFFF, lightAlpha: 0.22, darkAlpha: 0.24)
    static let edgeWidth: CGFloat = 1
}

/// Draws `solid` while Solid Buttons is on, `glass` (today's look) while it
/// is off. Only the branch shown is built.
struct SolidChromeSwitch<Solid: View, Glass: View>: View {
    @ViewBuilder let solid: () -> Solid
    @ViewBuilder let glass: () -> Glass

    @ObservedObject private var chrome = SolidChrome.shared

    var body: some View {
        if chrome.isOn { solid() } else { glass() }
    }
}

extension View {
    /// The solid look behind this view: `shape` filled opaque with a crisp
    /// edge and, unless `shadow` is false, a soft lift off the page.
    func solidChromeFill<S: InsettableShape>(_ shape: S, shadow: Bool = true) -> some View {
        background(
            shape
                .fill(SolidChrome.fill)
                .overlay(shape.strokeBorder(SolidChrome.edge, lineWidth: SolidChrome.edgeWidth))
                .shadow(color: Color.shade.opacity(shadow ? 0.28 : 0), radius: 6, x: 0, y: 2)
        )
    }

    /// `shape` solid while Solid Buttons is on, otherwise whatever `glass` draws.
    func solidChrome<S: InsettableShape, G: View>(_ shape: S, shadow: Bool = true,
                                                  @ViewBuilder glass: @escaping () -> G) -> some View {
        SolidChromeSwitch(solid: { self.solidChromeFill(shape, shadow: shadow) }, glass: glass)
    }
}
