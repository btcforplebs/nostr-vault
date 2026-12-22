import SwiftUI

extension View {
    /// On a scroll view: tells its `MotionStage` when a finger (or a wheel)
    /// has it, so an automatic move never fights one.
    func reportsFinger(to stage: MotionStage) -> some View {
        modifier(MotionFinger(stage: stage))
    }
}

private struct MotionFinger: ViewModifier {
    let stage: MotionStage

    func body(content: Content) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            content.onScrollPhaseChange { _, phase in
                switch phase {
                case .tracking: stage.finger(down: true)
                case .interacting: stage.dragged()
                default: stage.finger(down: false)
                }
            }
        } else {
            content.simultaneousGesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { _ in stage.dragged() }
                    .onEnded { _ in stage.finger(down: false) }
            )
        }
    }
}
