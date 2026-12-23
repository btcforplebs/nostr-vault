import SwiftUI

/// A short line and the full post it opens into trade places without anything
/// travelling between them (12-23, after build 122):
///
/// - The words and the header are at their final place and size on the first
///   frame, opening and closing.
/// - A picture fades in where it is laid out, under the words. Nothing grows
///   out of the line's small one or flies back to it.
/// - What moves is the card: it opens downwards, and closes, on the tap's own
///   spring.
///
/// The two transitions here draw nothing themselves. They carry the spring
/// down to the marks inside, and keep a leaving post until it ends.
extension AnyTransition {
    /// The opened post. In at once; the card's growing height reveals it.
    static var openPost: AnyTransition {
        .asymmetric(insertion: .openArrival, removal: .openDeparture)
    }

    /// The line. Gone at once, back at once.
    static var openLine: AnyTransition { .asymmetric(insertion: .openArrival, removal: .identity) }

    static var openArrival: AnyTransition {
        .modifier(active: Arrival(value: 0), identity: Arrival(value: 1))
    }

    static var takeTurns: AnyTransition {
        .asymmetric(insertion: .modifier(active: TakeTurns(value: 0, comes: true), identity: TakeTurns(value: 1, comes: true)),
                    removal: .modifier(active: TakeTurns(value: 0, comes: false), identity: TakeTurns(value: 1, comes: false)))
    }

    static var openDeparture: AnyTransition {
        .modifier(active: Departure(value: 0, isLeaving: true), identity: Departure(value: 1, isLeaving: false))
    }
}

private struct ArrivalKey: EnvironmentKey {
    static let defaultValue: Double = 1
}

private struct DepartureKey: EnvironmentKey {
    static let defaultValue: Double = 1
}

extension EnvironmentValues {
    /// How far a view that comes in has got: 0 on its first frame, 1 at rest.
    var openArrival: Double {
        get { self[ArrivalKey.self] }
        set { self[ArrivalKey.self] = newValue }
    }

    /// How much of a view that leaves is left: 1 at rest, 0 when gone.
    var openDeparture: Double {
        get { self[DepartureKey.self] }
        set { self[DepartureKey.self] = newValue }
    }
}

private struct Arrival: ViewModifier, Animatable {
    var value: Double
    var animatableData: Double {
        get { value }
        set { value = newValue }
    }
    func body(content: Content) -> some View { content.environment(\.openArrival, value) }
}

private struct Departure: ViewModifier, Animatable {
    var value: Double
    /// Not animated, so it is known on the first frame, when `value` is
    /// still 1: the post's words were seen under the line's for that frame.
    let isLeaving: Bool
    var animatableData: Double {
        get { value }
        set { value = newValue }
    }
    /// A row can leave on its own, or with the list it is in.
    @Environment(\.openDeparture) private var outer
    func body(content: Content) -> some View { content.environment(\.openDeparture, (isLeaving ? min(value, 0.999) : value) * outer) }
}

extension View {
    /// A post's words, which its line's replace when it closes.
    func opensAsWords() -> some View { modifier(Words()) }
    /// A post's pictures, and a line's small one.
    func opensAsPicture() -> some View { modifier(Picture()) }
    /// The whole post: closing, it is only seen under its line, which is
    /// `lineHeight` tall, so its picture never lies behind the line's words.
    func leavesUnderLine(_ lineHeight: CGFloat) -> some View { modifier(UnderLine(lineHeight: lineHeight)) }
}

private struct Words: ViewModifier {
    @Environment(\.openDeparture) private var departure
    func body(content: Content) -> some View {
        // Off in one frame, not on the tap's spring.
        content.animation(nil) { $0.opacity(OpenSwapMath.wordsOpacity(departure: departure)) }
    }
}

/// One half of a list giving way to another in the same place: what leaves is
/// gone before what comes shows, so no words are seen through others.
private struct TakeTurns: ViewModifier, Animatable {
    var value: Double
    let comes: Bool
    var animatableData: Double {
        get { value }
        set { value = newValue }
    }
    func body(content: Content) -> some View {
        content.opacity(comes ? OpenSwapMath.comingOpacity(arrival: value) : OpenSwapMath.goingOpacity(departure: value))
    }
}

private struct Picture: ViewModifier {
    @Environment(\.openArrival) private var arrival
    @Environment(\.openDeparture) private var departure
    func body(content: Content) -> some View {
        content.opacity(OpenSwapMath.pictureOpacity(arrival: arrival, departure: departure))
    }
}

private struct UnderLine: ViewModifier {
    let lineHeight: CGFloat
    @Environment(\.openDeparture) private var departure
    func body(content: Content) -> some View {
        content.clipShape(Cut(top: departure < 1 ? lineHeight : nil))
    }

    private struct Cut: Shape {
        /// Nil at rest: nothing is cut, not a zap's burst past the edge either.
        let top: CGFloat?
        func path(in rect: CGRect) -> Path {
            Path(CGRect(x: rect.minX - 200, y: rect.minY + (top ?? -200), width: rect.width + 400,
                        height: max(0, rect.height - (top ?? -400))))
        }
    }
}
