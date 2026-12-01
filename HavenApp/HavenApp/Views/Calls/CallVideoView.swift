import SwiftUI
@preconcurrency import WebRTC

/// Shows one WebRTC video track (yours or theirs) on the call screen.
struct CallVideoView: View {
    let track: RTCVideoTrack

    var body: some View {
        CallVideoRenderer(track: track)
            .background(Color.black)
    }
}

#if os(iOS)
private struct CallVideoRenderer: UIViewRepresentable {
    let track: RTCVideoTrack

    func makeUIView(context: Context) -> RTCMTLVideoView {
        let view = RTCMTLVideoView()
        view.videoContentMode = .scaleAspectFill
        track.add(view)
        context.coordinator.attached = track
        return view
    }

    func updateUIView(_ view: RTCMTLVideoView, context: Context) {
        guard context.coordinator.attached !== track else { return }
        context.coordinator.attached?.remove(view)
        track.add(view)
        context.coordinator.attached = track
    }

    static func dismantleUIView(_ view: RTCMTLVideoView, coordinator: Coordinator) {
        coordinator.attached?.remove(view)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var attached: RTCVideoTrack? }
}
#else
private struct CallVideoRenderer: NSViewRepresentable {
    let track: RTCVideoTrack

    func makeNSView(context: Context) -> RTCMTLNSVideoView {
        let view = RTCMTLNSVideoView()
        track.add(view)
        context.coordinator.attached = track
        return view
    }

    func updateNSView(_ view: RTCMTLNSVideoView, context: Context) {
        guard context.coordinator.attached !== track else { return }
        context.coordinator.attached?.remove(view)
        track.add(view)
        context.coordinator.attached = track
    }

    static func dismantleNSView(_ view: RTCMTLNSVideoView, coordinator: Coordinator) {
        coordinator.attached?.remove(view)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var attached: RTCVideoTrack? }
}
#endif
