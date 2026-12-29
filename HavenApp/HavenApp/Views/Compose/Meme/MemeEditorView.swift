import SwiftUI
import UniformTypeIdentifiers

/// Writes captions on a template: add text boxes, drag them where they go,
/// pull the corner handle (or pinch) to resize, then Attach makes a PNG. On
/// a GIF the captions also get a show-from/show-to range on its timeline,
/// and Attach makes an animated GIF.
struct MemeEditorView: View {
    let template: MemeTemplate
    /// Closes the whole Meme sheet (a swipe down); Back only leaves the editor.
    let onClose: () -> Void
    /// The finished PNG or GIF. The caller uploads and attaches it.
    var onAttach: (MemeExport) -> Void

    /// The canvas's coordinate space: drags are measured in it, not in the
    /// box being dragged, which moves under the finger.
    static let space = "memeCanvas"

    @State private var image: CGImage?
    @State private var loadError: String?
    @State private var boxes: [MemeTextBox] = []
    @State private var selectedID: MemeTextBox.ID?
    @State private var isExporting = false
    /// The export under way, cancelled if the editor closes first so an
    /// abandoned meme never lands in the note.
    @State private var exportTask: Task<Void, Never>?
    @State private var exportError: String?
    // A GIF: its frames, the playhead in seconds, and the full GIF's load.
    @State private var animation: MemeAnimation?
    @State private var time: Double = 0
    @State private var isPlaying = true
    @State private var animationError: String?
    @FocusState private var textFocused: Bool
    @Environment(\.dismiss) private var goBack
    /// The boxes the template opened with.
    @State private var openedBoxes: [MemeTextBox] = []
    @State private var leaving: DiscardQuestion?
    private var changed: Bool { boxes != openedBoxes }

    // Where a gesture started, so each move applies to the box as it was.
    // Each gesture clears only its own start: a pinch ending mid-drag must
    // not make the drag re-anchor (and jump) on its next move.
    @State private var dragStart: MemeTextBox?
    @State private var scaleStart: MemeTextBox?

    private var isGIF: Bool { template.animationURL != nil }
    /// The picture on the canvas: the GIF's frame at the playhead, or the
    /// still (a GIF's small still until the GIF itself is in).
    private var shownImage: CGImage? {
        animation.map { $0.frames[$0.frameIndex(at: time)] } ?? image
    }
    /// The part of the GIF the current frame covers: captions whose range
    /// overlaps it show, the same rule the export uses.
    private var frameSpan: ClosedRange<Double> {
        animation.map { $0.span(ofFrame: $0.frameIndex(at: time)) } ?? 0...0
    }

    private var selectedIndex: Int? { boxes.firstIndex { $0.id == selectedID } }
    private var selected: MemeTextBox? { boxes.first { $0.id == selectedID } }
    private var hasText: Bool {
        boxes.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let image = shownImage {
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
        // Back asks too, once there is something to lose.
        .navigationBarBackButtonHidden(changed)
        .asksBeforeClosing($leaving, title: "Discard this meme?", changed: changed, close: onClose)
        .toolbar {
            if changed {
                ToolbarItem(placement: .cancellationAction) {
                    Button { leaving = DiscardQuestion { goBack() } } label: {
                        Label("Back", systemImage: "chevron.backward")
                    }
                    .accessibilityLabel("Back")
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Attach") { attach() }
                    .fontWeight(.bold)
                    // A GIF waits for its frames: attaching the still would lose the motion.
                    .disabled(image == nil || (isGIF && animation == nil) || !hasText || isExporting)
                    .accessibilityHint(isGIF ? "Adds the meme to your note as a GIF" : "Adds the meme to your note as a picture")
            }
        }
        .task { if image == nil { await load() } }
        .onDisappear { exportTask?.cancel() }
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
            ForEach(boxes) { box in
                let live = $boxes.element(box)
                let shown = animation == nil || box.isShown(during: frameSpan)
                MemeTextBoxHandle(
                    box: box,
                    canvas: size,
                    isSelected: box.id == selectedID,
                    onSelect: { select(box.id) },
                    onEdit: { select(box.id); textFocused = true },
                    onDrag: { translation in
                        if dragStart?.id != box.id { dragStart = live.wrappedValue; select(box.id) }
                        guard let start = dragStart else { return }
                        live.wrappedValue.move(to: CGPoint(x: start.center.x + translation.width / size.width,
                                                           y: start.center.y + translation.height / size.height))
                    },
                    onScale: { factor in
                        if scaleStart?.id != box.id { scaleStart = live.wrappedValue; select(box.id) }
                        guard let start = scaleStart else { return }
                        live.wrappedValue.scale(by: factor, from: start)
                    },
                    onDragEnd: { dragStart = nil },
                    onScaleEnd: { scaleStart = nil },
                    onNudge: { dx, dy in
                        let center = live.wrappedValue.center
                        live.wrappedValue.move(to: CGPoint(x: center.x + dx, y: center.y + dy))
                    }
                )
                // Off at this point of the GIF: hidden, or faint while
                // selected so it can still be moved and typed into.
                .opacity(shown ? 1 : (box.id == selectedID ? 0.35 : 0))
                .allowsHitTesting(shown || box.id == selectedID)
            }
        }
        .frame(width: size.width, height: size.height)
        .coordinateSpace(name: Self.space)
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 10) {
            if isGIF { timeline }
            if let exportError {
                Label(exportError, systemImage: "exclamationmark.triangle.fill")
                    .font(.appCaption)
                    .foregroundColor(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let selected {
                HStack(spacing: 8) {
                    TextField("Type your caption", text: $boxes.element(selected).text, axis: .vertical)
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
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        if isGIF { Text("Making the GIF…").font(.appCaption).foregroundColor(.secondary) }
                    }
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

    /// Play, scrub and the selected caption's show range; a loading or
    /// retry row until the GIF's frames are in.
    @ViewBuilder
    private var timeline: some View {
        if let animation {
            MemeTimeline(animation: animation,
                         time: $time,
                         isPlaying: $isPlaying,
                         caption: selected.map { $boxes.element($0) },
                         captionName: selectedIndex.map { "Text \($0 + 1)" } ?? "Text")
        } else if let animationError {
            HStack(spacing: 10) {
                Label(animationError, systemImage: "exclamationmark.triangle")
                    .font(.appCaption)
                    .foregroundColor(.secondary)
                Spacer()
                Button("Try Again") { Task { await loadAnimation() } }
                    .font(.appSystem(size: 14, weight: .semibold))
                    .frame(minHeight: 44)
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Loading the GIF…").font(.appCaption).foregroundColor(.secondary)
                Spacer()
            }
            .frame(height: 44)
        }
    }

    // MARK: - Actions

    private func load() async {
        loadError = nil
        do {
            let loaded = try await MemeRenderer.loadFirstFrame(from: template.imageURL)
            image = loaded
            if boxes.isEmpty {
                boxes = MemeTextBox.starting(count: min(3, template.boxCount))
                openedBoxes = boxes
                selectedID = boxes.first?.id
            }
        } catch {
            loadError = (error as? LocalizedError)?.errorDescription ?? MemeRenderer.LoadError.unavailable.errorDescription
            return
        }
        await loadAnimation()
    }

    /// The full GIF, fetched only now it has been picked (the grid and the
    /// first look use its small still).
    private func loadAnimation() async {
        guard let url = template.animationURL, animation == nil else { return }
        animationError = nil
        do {
            let loaded = try await MemeAnimation.load(from: url)
            time = 0
            animation = loaded
        } catch {
            animationError = (error as? LocalizedError)?.errorDescription ?? "Couldn't load the GIF."
        }
    }

    private func select(_ id: MemeTextBox.ID) {
        guard selectedID != id else { return }
        withAnimation(Motion.control) { selectedID = id }
    }

    private func deselect() {
        textFocused = false
        withAnimation(Motion.control) { selectedID = nil }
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
        exportError = nil
        textFocused = false
        isPlaying = false
        let finished = boxes
        // A frame later so the button shows it's working before the draw.
        exportTask = Task { @MainActor in
            defer { isExporting = false; exportTask = nil }
            if let animation {
                let result = await MemeGIFRenderer.gif(animation: animation, boxes: finished)
                // Left (Back, or the sheet closed) while it was making: drop it.
                guard !Task.isCancelled else { return }
                switch result {
                case .success(let gif): onAttach(MemeExport(data: gif, type: .gif))
                case .failure(let error): exportError = error.errorDescription
                }
                return
            }
            guard let png = MemeRenderer.png(image: image, boxes: finished) else {
                exportError = "Couldn't make the picture. Try again."
                return
            }
            onAttach(MemeExport(data: png, type: .png))
        }
    }
}
