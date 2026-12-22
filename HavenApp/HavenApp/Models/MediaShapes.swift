import SwiftUI

/// The shape (width / height) of every picture and clip drawn this session.
/// A row that scrolls off and back, or a line that opens into its post, takes
/// its final height on the first frame instead of when the file has loaded.
@MainActor
final class MediaShapes {
    static let shared = MediaShapes()
    private var ratios: [URL: CGFloat] = [:]

    subscript(url: URL) -> CGFloat? {
        get { ratios[url] }
        set {
            guard let newValue, newValue > 0, newValue.isFinite else { return }
            ratios[url] = newValue
        }
    }
}

/// One opened post's promise that its pictures don't change shape while it is
/// open: the first answer for each is kept. A picture nothing is known about
/// yet gets a 4:3 box and is fitted inside it when it lands (Logen 12-22: no
/// late resize); it has its own shape the next time.
final class HeldMediaShapes {
    static let unknown: CGFloat = 4 / 3
    private var held: [URL: CGFloat] = [:]

    func ratio(for url: URL, known: CGFloat?) -> CGFloat {
        if let ratio = held[url] { return ratio }
        let ratio = known.flatMap { $0 > 0 && $0.isFinite ? $0 : nil } ?? Self.unknown
        held[url] = ratio
        return ratio
    }
}

private struct HeldMediaShapesKey: EnvironmentKey {
    static let defaultValue: HeldMediaShapes? = nil
}

extension EnvironmentValues {
    /// Set inside a post a tap opened; nil where a row may still find its shape.
    var heldMediaShapes: HeldMediaShapes? {
        get { self[HeldMediaShapesKey.self] }
        set { self[HeldMediaShapesKey.self] = newValue }
    }
}

/// Holds the shapes of everything inside for as long as it is on screen.
struct HoldsMediaShapes<Content: View>: View {
    var holds = true
    @ViewBuilder let content: Content
    @State private var shapes = HeldMediaShapes()

    var body: some View {
        content.environment(\.heldMediaShapes, holds ? shapes : nil)
    }
}
