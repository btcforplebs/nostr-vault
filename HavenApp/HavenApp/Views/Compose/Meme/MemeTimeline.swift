import SwiftUI

/// The GIF's timeline under the meme canvas: play/pause, a strip of frames
/// to scrub along, and, for the selected caption, a trim-style window whose
/// two handles set when it shows and when it goes. Owns the playback clock:
/// while playing it steps `time` through the frames at their own delays.
struct MemeTimeline: View {
    let animation: MemeAnimation
    /// Seconds into the GIF: the frame the canvas shows.
    @Binding var time: Double
    @Binding var isPlaying: Bool
    /// The selected caption, whose show range the handles edit; nil hides them.
    var caption: Binding<MemeTextBox>?
    /// "Text 2": names the caption in the summary line and to VoiceOver.
    var captionName: String = "Text"

    private enum Grab: Equatable { case playhead, from, to }
    @State private var grab: Grab?
    @State private var wasPlaying = false
    /// How far the grabbed handle's edge was from the finger, in points, so
    /// the handle moves with the finger instead of jumping under it.
    @State private var grabOffset: CGFloat = 0

    private static let trackHeight: CGFloat = 44
    private static let handleWidth: CGFloat = 14

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                playButton
                // Inset by a handle's width each side, so a handle at 0 s or
                // the end sits beside the strip rather than off it.
                GeometryReader { geo in track(width: max(1, geo.size.width - Self.handleWidth * 2)) }
                    .frame(height: Self.trackHeight)
            }
            summary
        }
        .task(id: isPlaying) { await play() }
    }

    // MARK: - Pieces

    private var playButton: some View {
        Button { isPlaying.toggle() } label: {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.appSystem(size: 17, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Color.havenPurple))
                .contentTransition(Motion.isReduced ? .identity : .symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isPlaying ? "Pause" : "Play")
    }

    private func track(width: CGFloat) -> some View {
        let duration = max(0.01, animation.duration)
        let x = { (seconds: Double) in CGFloat(seconds / duration) * width }
        return ZStack(alignment: .leading) {
            filmstrip(width: width)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            if let caption {
                let box = caption.wrappedValue
                let from = CGFloat(box.showFrom) * width
                let to = CGFloat(box.showTo) * width
                // Outside the caption's range: dimmed.
                Color.black.opacity(0.55)
                    .frame(width: max(0, from)).frame(height: Self.trackHeight)
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 8, bottomLeadingRadius: 8))
                    .allowsHitTesting(false)
                Color.black.opacity(0.55)
                    .frame(width: max(0, width - to)).frame(height: Self.trackHeight)
                    .clipShape(UnevenRoundedRectangle(bottomTrailingRadius: 8, topTrailingRadius: 8))
                    .offset(x: to)
                    .allowsHitTesting(false)
                rangeWindow(from: from, to: to)
            }
            playhead
                .offset(x: x(time) - 1.5)
                .allowsHitTesting(false)
        }
        .frame(width: width, height: Self.trackHeight, alignment: .leading)
        .padding(.horizontal, Self.handleWidth)
        .contentShape(Rectangle())
        .gesture(
            // Local to the padded strip; the drag maths takes the inset off.
            DragGesture(minimumDistance: 0)
                .onChanged { drag($0, width: width) }
                .onEnded { _ in endDrag() }
        )
        .accessibilityElement(children: .contain)
        .overlay { accessibilityControls(width: width) }
    }

    private func filmstrip(width: CGFloat) -> some View {
        let aspect = animation.size.width / max(1, animation.size.height)
        let cellWidth = max(16, Self.trackHeight * aspect)
        let count = max(1, Int((width / cellWidth).rounded(.up)))
        return HStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { i in
                let t = animation.duration * Double(i) / Double(count)
                Image(decorative: animation.frames[animation.frameIndex(at: t)], scale: 1)
                    .resizable()
                    .scaledToFill()
                    .frame(width: width / CGFloat(count), height: Self.trackHeight)
                    .clipped()
            }
        }
        .frame(width: width, height: Self.trackHeight)
        .background(Color.black)
    }

    /// The caption's show range: a purple frame with a grip at each end.
    private func rangeWindow(from: CGFloat, to: CGFloat) -> some View {
        let grip = { (active: Bool) in
            RoundedRectangle(cornerRadius: 3)
                .fill(Color.havenPurple)
                .overlay(Capsule().fill(Color.white).frame(width: 2.5, height: 14))
                .frame(width: Self.handleWidth, height: Self.trackHeight)
                .scaleEffect(y: active ? Motion.scale(1.08) : 1)
        }
        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.havenPurple, lineWidth: 3)
                .frame(width: max(Self.handleWidth * 2, to - from + Self.handleWidth * 2), height: Self.trackHeight)
            grip(grab == .from)
            grip(grab == .to)
                .offset(x: max(Self.handleWidth, to - from + Self.handleWidth))
        }
        .offset(x: from - Self.handleWidth)
        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        .allowsHitTesting(false)
        .animation(Motion.control, value: grab)
    }

    private var playhead: some View {
        Capsule()
            .fill(Color.white)
            .frame(width: 3, height: Self.trackHeight + 8)
            .shadow(color: .black.opacity(0.5), radius: 1.5)
    }

    private var summary: some View {
        HStack {
            if let caption {
                let box = caption.wrappedValue
                Label("\(captionName) shows \(seconds(box.showFrom * animation.duration))–\(seconds(box.showTo * animation.duration))",
                      systemImage: "text.badge.checkmark")
                    .foregroundColor(.accentText)
            } else {
                Text("Select a text box to set when it shows")
                    .foregroundColor(.secondary)
            }
            Spacer(minLength: 8)
            Text("\(seconds(time)) / \(seconds(animation.duration))")
                .foregroundColor(.secondary)
        }
        .font(.appCaption.monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.leading, 54 + Self.handleWidth)
        .accessibilityHidden(true)
    }

    private func seconds(_ value: Double) -> String {
        String(format: "%.1f s", value)
    }

    // MARK: - Dragging

    /// A touch near a handle (within 22 pt of the grip's middle, where it is
    /// drawn: "from" sits just left of its value, "to" just right) moves
    /// that handle, keeping the finger's offset; anywhere else scrubs. The playhead
    /// follows a handle too, so the canvas shows the frame being chosen.
    private func drag(_ value: DragGesture.Value, width: CGFloat) {
        let inset = Self.handleWidth
        let fraction = Double(min(max(0, (value.location.x - inset) / max(1, width)), 1))
        if grab == nil {
            wasPlaying = isPlaying
            isPlaying = false
            grab = .playhead
            grabOffset = 0
            if let box = caption?.wrappedValue {
                let start = value.startLocation.x - inset
                let fromX = CGFloat(box.showFrom) * width - Self.handleWidth / 2
                let toX = CGFloat(box.showTo) * width + Self.handleWidth / 2
                let dFrom = abs(start - fromX), dTo = abs(start - toX)
                if min(dFrom, dTo) <= 22 {
                    grab = dFrom <= dTo ? .from : .to
                    let edge = CGFloat(grab == .from ? box.showFrom : box.showTo) * width
                    grabOffset = edge - start
                }
            }
        }
        let handleFraction = Double(min(max(0, (value.location.x - inset + grabOffset) / max(1, width)), 1))
        switch grab {
        case .from:
            caption?.wrappedValue.setShowFrom(handleFraction)
            time = (caption?.wrappedValue.showFrom ?? fraction) * animation.duration
        case .to:
            caption?.wrappedValue.setShowTo(handleFraction)
            // Show the last frame inside the range, not the first one after.
            let end = (caption?.wrappedValue.showTo ?? fraction) * animation.duration
            time = animation.starts[max(0, animation.frameIndex(at: max(0, end - 0.001)))]
        default:
            time = fraction * animation.duration
        }
    }

    private func endDrag() {
        // A scrub resumes playing if it was; trimming leaves it paused on
        // the chosen frame.
        if grab == .playhead && wasPlaying { isPlaying = true }
        grab = nil
    }

    // MARK: - Playback

    private func play() async {
        guard isPlaying, !animation.frames.isEmpty else { return }
        var index = animation.frameIndex(at: time)
        if index >= animation.frames.count - 1 && time >= animation.duration { index = 0 }
        while !Task.isCancelled && isPlaying {
            time = animation.starts[index]
            let delay = animation.delays[index]
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, isPlaying else { return }
            index = (index + 1) % animation.frames.count
        }
    }

    // MARK: - VoiceOver

    /// The strip as adjustable elements: the playhead steps a frame, each
    /// handle a tenth of a second.
    private func accessibilityControls(width: CGFloat) -> some View {
        let step = 0.1 / max(0.1, animation.duration)
        return HStack(spacing: 0) {
            Color.clear
                .accessibilityElement()
                .accessibilityLabel("Timeline")
                .accessibilityValue("\(seconds(time)) of \(seconds(animation.duration))")
                .accessibilityAdjustableAction { direction in
                    isPlaying = false
                    let index = animation.frameIndex(at: time)
                    let next = direction == .increment ? min(animation.frames.count - 1, index + 1) : max(0, index - 1)
                    time = animation.starts[next]
                }
            if let caption {
                Color.clear
                    .frame(width: 1)
                    .accessibilityElement()
                    .accessibilityLabel("\(captionName) shows from")
                    .accessibilityValue(seconds(caption.wrappedValue.showFrom * animation.duration))
                    .accessibilityAdjustableAction { direction in
                        caption.wrappedValue.setShowFrom(caption.wrappedValue.showFrom + (direction == .increment ? step : -step))
                    }
                Color.clear
                    .frame(width: 1)
                    .accessibilityElement()
                    .accessibilityLabel("\(captionName) shows until")
                    .accessibilityValue(seconds(caption.wrappedValue.showTo * animation.duration))
                    .accessibilityAdjustableAction { direction in
                        caption.wrappedValue.setShowTo(caption.wrappedValue.showTo + (direction == .increment ? step : -step))
                    }
            }
        }
        .allowsHitTesting(false)
    }
}
