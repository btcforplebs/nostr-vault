import SwiftUI

/// Writes captions on a template: add text boxes, drag them where they go,
/// pull the corner handle (or pinch) to resize, then Attach makes a PNG.
struct MemeEditorView: View {
    let template: MemeTemplate
    /// The finished PNG. The caller uploads and attaches it.
    var onAttach: (Data) -> Void

    /// The canvas's coordinate space: drags are measured in it, not in the
    /// box being dragged, which moves under the finger.
    static let space = "memeCanvas"

    @State private var image: CGImage?
    @State private var loadError: String?
    @State private var boxes: [MemeTextBox] = []
    @State private var selectedID: MemeTextBox.ID?
    @State private var isExporting = false
    @FocusState private var textFocused: Bool

    // Where a gesture started, so each move applies to the box as it was.
    @State private var dragStart: MemeTextBox?
    @State private var scaleStart: MemeTextBox?

    private var selectedIndex: Int? { boxes.firstIndex { $0.id == selectedID } }
    private var hasText: Bool {
        boxes.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let image {
                GeometryReader { geo in
                    let size = fitted(image, in: geo.size)
                    canvas(image, size: size)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(16)
                controls
            } else if let loadError {
                MemeMessage(icon: "exclamationmark.triangle", text: loadError) {
                    Button("Try Again") { Task { await load() } }
                        .buttonStyle(.borderedProminent)
                        .tint(.havenPurple)
                }
            } else {
                ProgressView()
                    .controlSize(.large)
                    .tint(.havenPurple)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Loading template")
            }
        }
        .background(Color.platformSecondaryGroupedBackground)
        .navigationTitle(template.name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Attach") { attach() }
                    .fontWeight(.bold)
                    .disabled(image == nil || !hasText || isExporting)
                    .accessibilityHint("Adds the meme to your note as a picture")
            }
        }
        .task { if image == nil { await load() } }
    }

    // MARK: - Canvas

    private func fitted(_ image: CGImage, in space: CGSize) -> CGSize {
        let ratio = CGFloat(image.width) / CGFloat(max(1, image.height))
        guard space.width > 0, space.height > 0 else { return .zero }
        return space.width / space.height > ratio
            ? CGSize(width: space.height * ratio, height: space.height)
            : CGSize(width: space.width, height: space.width / ratio)
    }

    private func canvas(_ image: CGImage, size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.high)
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                .contentShape(Rectangle())
                .onTapGesture { deselect() }
                .accessibilityLabel(template.name)
            ForEach($boxes) { $box in
                MemeTextBoxHandle(
                    box: box,
                    canvas: size,
                    isSelected: box.id == selectedID,
                    onSelect: { select(box.id) },
                    onEdit: { select(box.id); textFocused = true },
                    onDrag: { translation in
                        if dragStart?.id != box.id { dragStart = box; select(box.id) }
                        guard let start = dragStart else { return }
                        box.move(to: CGPoint(x: start.center.x + translation.width / size.width,
                                             y: start.center.y + translation.height / size.height))
                    },
                    onScale: { factor in
                        if scaleStart?.id != box.id { scaleStart = box; select(box.id) }
                        guard let start = scaleStart else { return }
                        box.scale(by: factor, from: start)
                    },
                    onGestureEnd: { dragStart = nil; scaleStart = nil },
                    onNudge: { dx, dy in
                        box.move(to: CGPoint(x: box.center.x + dx, y: box.center.y + dy))
                    }
                )
            }
        }
        .frame(width: size.width, height: size.height)
        .coordinateSpace(name: Self.space)
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 10) {
            if let index = selectedIndex {
                HStack(spacing: 8) {
                    TextField("Type your caption", text: $boxes[index].text, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.appSystem(size: 16, weight: .semibold))
                        .lineLimit(1...3)
                        .focused($textFocused)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(Color.platformTertiaryGroupedBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10)
                            .stroke(textFocused ? Color.havenPurple.opacity(0.6) : Color.platformSeparator,
                                    lineWidth: textFocused ? 1.5 : 0.8))
                    Button(role: .destructive) { deleteSelected() } label: {
                        Image(systemName: "trash")
                            .font(.appSystem(size: 16, weight: .semibold))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.red)
                    .accessibilityLabel("Delete this text box")
                }
            }
            HStack(spacing: 12) {
                Button { addBox() } label: {
                    Label("Add Text", systemImage: "plus")
                        .font(.appSystem(size: 15, weight: .semibold))
                        .frame(minHeight: 44)
                        .padding(.horizontal, 16)
                        .background(Color.havenPurple.opacity(0.12))
                        .foregroundColor(.accentText)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                Spacer()
                if isExporting {
                    ProgressView().controlSize(.small)
                } else {
                    Text(selectedID == nil ? "Tap a box to type" : "Drag to move · pull the corner to resize")
                        .font(.appCaption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }

    // MARK: - Actions

    private func load() async {
        loadError = nil
        do {
            let loaded = try await MemeRenderer.loadFirstFrame(from: template.imageURL)
            image = loaded
            if boxes.isEmpty {
                boxes = MemeTextBox.starting(count: min(3, template.boxCount))
                selectedID = boxes.first?.id
            }
        } catch {
            loadError = (error as? LocalizedError)?.errorDescription ?? MemeRenderer.LoadError.unavailable.errorDescription
        }
    }

    private func select(_ id: MemeTextBox.ID) {
        guard selectedID != id else { return }
        withAnimation(.easeOut(duration: 0.15)) { selectedID = id }
    }

    private func deselect() {
        textFocused = false
        withAnimation(.easeOut(duration: 0.15)) { selectedID = nil }
    }

    private func addBox() {
        // Below the last box, or the middle when there is none.
        let y = boxes.last.map { min(0.9, $0.center.y + 0.15) } ?? 0.5
        let box = MemeTextBox(center: CGPoint(x: 0.5, y: y))
        boxes.append(box)
        selectedID = box.id
        textFocused = true
    }

    private func deleteSelected() {
        guard let index = selectedIndex else { return }
        boxes.remove(at: index)
        selectedID = nil
        textFocused = false
    }

    private func attach() {
        guard let image, !isExporting else { return }
        isExporting = true
        textFocused = false
        let finished = boxes
        // A frame later so the button shows it's working before the draw.
        Task { @MainActor in
            defer { isExporting = false }
            guard let png = MemeRenderer.png(image: image, boxes: finished) else {
                loadError = "Couldn't make the picture. Try again."
                return
            }
            onAttach(png)
        }
    }
}

/// A text box on the editor canvas: the caption, plus a dashed frame and a
/// corner handle while it is selected. Drag moves it; the handle or a pinch
/// resizes it. VoiceOver gets the same moves as actions.
private struct MemeTextBoxHandle: View {
    let box: MemeTextBox
    let canvas: CGSize
    let isSelected: Bool
    var onSelect: () -> Void
    var onEdit: () -> Void
    var onDrag: (CGSize) -> Void
    var onScale: (CGFloat) -> Void
    var onGestureEnd: () -> Void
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
                    .onEnded { _ in onGestureEnd() }
            )
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { onScale($0.magnification) }
                    .onEnded { _ in onGestureEnd() }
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
            .accessibilityAction(named: "Bigger") { onScale(1.15); onGestureEnd() }
            .accessibilityAction(named: "Smaller") { onScale(0.87); onGestureEnd() }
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
                    .onEnded { _ in handleStartWidth = nil; onGestureEnd() }
            )
            .accessibilityHidden(true)
    }
}

/// A centred icon, a line of text and an optional button: the editor's and
/// picker's loading-failed and nothing-found states.
struct MemeMessage<Action: View>: View {
    let icon: String
    let text: String
    @ViewBuilder var action: () -> Action

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: icon)
                .font(.appSystem(size: 40, weight: .thin))
                .foregroundColor(.accentText.opacity(0.6))
            Text(text)
                .font(.appSystem(size: 14, weight: .medium))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            action()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension MemeMessage where Action == EmptyView {
    init(icon: String, text: String) {
        self.init(icon: icon, text: text) { EmptyView() }
    }
}
