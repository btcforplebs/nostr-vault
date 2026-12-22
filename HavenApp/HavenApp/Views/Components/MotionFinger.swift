import SwiftUI
#if os(macOS)
import AppKit
#endif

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
        reporting(content).onDisappear { stage.left() }
    }

    @ViewBuilder
    private func reporting(_ content: Content) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            content.onScrollPhaseChange { _, phase in
                switch phase {
                case .tracking: stage.finger(down: true)
                case .interacting: stage.dragged()
                case .decelerating, .animating:
                    // Before the finger is off: one isn't at rest between the two.
                    stage.scrolling(true)
                    stage.finger(down: false)
                default:
                    stage.scrolling(false)
                    stage.finger(down: false)
                }
            }
        } else {
            #if os(macOS)
            content.modifier(WheelWatch(stage: stage))
            #else
            content.simultaneousGesture(
                DragGesture(minimumDistance: 8).onChanged { _ in
                    stage.nudged()
                }
            )
            #endif
        }
    }
}

#if os(macOS)
/// macOS 14 doesn't report scroll phases, and a wheel or a trackpad is no
/// drag gesture there. (From macOS 15 on both come as `.interacting`.)
private struct WheelWatch: ViewModifier {
    let stage: MotionStage
    @State private var isOver = false
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .onHover { isOver = $0 }
            .onAppear {
                guard monitor == nil else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                    if isOver, event.scrollingDeltaY != 0 {
                        stage.nudged()
                    }
                    return event
                }
            }
            .onDisappear {
                monitor.map(NSEvent.removeMonitor)
                monitor = nil
            }
    }
}
#endif
