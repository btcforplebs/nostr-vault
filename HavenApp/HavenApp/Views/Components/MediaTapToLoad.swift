import SwiftUI

/// The tap-to-load box (NV 3.5 media engine): in Low data a photo over 5 MB
/// waits here with its size until a tap (Logen 84f52f3e). Fills its frame.
/// Android twin: `ui/components/MediaTapToLoad.kt`.
struct MediaTapToLoad: View {
    /// The file's size when known.
    let bytes: Int64?
    var compact: Bool = false
    let load: () -> Void

    var body: some View {
        Button(action: load) {
            ZStack {
                Rectangle().fill(Color.gray.opacity(0.12))
                VStack(spacing: compact ? 2 : 6) {
                    Image(systemName: "arrow.down.circle")
                        .font(.appSystem(size: compact ? 18 : 26, weight: .medium))
                    if !compact {
                        Text("Tap to load")
                            .font(.appSystem(size: 13, weight: .semibold))
                    }
                    if let size = MediaPolicy.sizeLabel(bytes) {
                        Text(size)
                            .font(.appSystem(size: compact ? 10 : 12).monospacedDigit())
                            .foregroundColor(.secondary)
                    }
                }
                .foregroundColor(.accentText)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(MediaPolicy.sizeLabel(bytes).map { "Load photo, \($0)" } ?? "Load photo")
        .accessibilityHint("Low Data is on")
    }
}
