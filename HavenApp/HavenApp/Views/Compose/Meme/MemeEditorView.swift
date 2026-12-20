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
