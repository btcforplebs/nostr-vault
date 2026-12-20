import SwiftUI

/// A text box on the editor canvas: the caption, plus a dashed frame and a
/// corner handle while it is selected. Drag moves it; the handle or a pinch
/// resizes it. VoiceOver gets the same moves as actions.
struct MemeTextBoxHandle: View {
    let box: MemeTextBox
    let canvas: CGSize
    let isSelected: Bool
    var onSelect: () -> Void
    var onEdit: () -> Void
    var onDrag: (CGSize) -> Void
    var onScale: (CGFloat) -> Void
    /// Each gesture ends only itself, so a drag and a pinch at once don't
    /// cut each other's start point short.
    var onDragEnd: () -> Void
    var onScaleEnd: () -> Void
    var onNudge: (CGFloat, CGFloat) -> Void

    @State private var handleStartWidth: CGFloat?

    var body: some View {
        let width = box.width * canvas.width
        MemeCaptionText(text: box.text,
                        fontSize: box.fontSize * canvas.width,
                        width: width,
                        placeholder: "TAP TO TYPE")
            .padding(.vertical, 4)
            .frame(width: width)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                        .foregroundColor(.white)
                        .shadow(color: .black.opacity(0.6), radius: 1)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if isSelected { resizeHandle(width: width) }
            }
            .onTapGesture(count: 2) { onEdit() }
            .onTapGesture { onSelect() }
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .named(MemeEditorView.space))
                    .onChanged { onDrag($0.translation) }
                    .onEnded { _ in onDragEnd() }
            )
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { onScale($0.magnification) }
                    .onEnded { _ in onScaleEnd() }
            )
            .position(x: box.center.x * canvas.width, y: box.center.y * canvas.height)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(box.text.isEmpty ? "Empty text box" : "Text box: \(box.text)")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityHint("Double-tap to type. Swipe up or down for more actions.")
            .accessibilityAction { onEdit() }
            .accessibilityAction(named: "Move up") { onNudge(0, -0.05) }
            .accessibilityAction(named: "Move down") { onNudge(0, 0.05) }
            .accessibilityAction(named: "Move left") { onNudge(-0.05, 0) }
            .accessibilityAction(named: "Move right") { onNudge(0.05, 0) }
            .accessibilityAction(named: "Bigger") { onScale(1.15); onScaleEnd() }
            .accessibilityAction(named: "Smaller") { onScale(0.87); onScaleEnd() }
    }

    /// 22 pt dot with a 44 pt hit area. Dragging it right or down grows the
    /// box from its centre, so the factor is the new half-width over the old.
    private func resizeHandle(width: CGFloat) -> some View {
        Circle()
            .fill(Color.havenPurple)
            .overlay(Circle().stroke(Color.white, lineWidth: 2))
            .overlay(Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(.white))
            .frame(width: 22, height: 22)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .offset(x: 16, y: 16)
            .highPriorityGesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named(MemeEditorView.space))
                    .onChanged { value in
                        let start = handleStartWidth ?? width
                        if handleStartWidth == nil { handleStartWidth = width }
                        let grow = (value.translation.width + value.translation.height) / 2
                        onScale(max(0.1, (start / 2 + grow) / max(1, start / 2)))
                    }
                    .onEnded { _ in handleStartWidth = nil; onScaleEnd() }
            )
            .accessibilityHidden(true)
    }
}
