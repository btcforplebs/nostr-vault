import SwiftUI
import AVKit
import CryptoKit
import os.log

struct FeedMediaViewer: View {
    let url: URL
    var enableDragDismiss: Bool = true
    var onDismiss: (() -> Void)? = nil
    /// False for the pages a pager builds either side of the one showing.
    var isOnScreen: Bool = true
    /// What the opening screen adds (Media page, profile grid); nil from the feed.
    var extras: MediaViewerExtras? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.mediaZoomPresented) private var zoomPresented
    @EnvironmentObject var nostrService: NostrService
    @EnvironmentObject var configService: ConfigService

    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    @State var isVideo: Bool = false
    @State var isGIF: Bool = false
    @State var isLoadingType: Bool = true
    /// Set as the swipe lets go to close: the photo glides home while the
    /// black and the buttons stay gone, instead of coming back as `offset`
    /// animates to zero.
    @State private var isClosing = false
    /// Set the moment any close starts (X, swipe let-go, PiP), so the phone
    /// turns upright before the viewer zooms back into the post.
    @State private var closeStarted = false

    init(url: URL, enableDragDismiss: Bool = true, isOnScreen: Bool = true,
         extras: MediaViewerExtras? = nil, onDismiss: (() -> Void)? = nil) {
        self.url = url
        self.enableDragDismiss = enableDragDismiss
        self.isOnScreen = isOnScreen
        self.extras = extras
        self.onDismiss = onDismiss
        // A kind the feed already resolved is known before the first frame,
        // so the zoom never catches a spinner.
        if let kind = MediaKindResolver.cachedKind(for: url, mimeHint: extras?.mimeHint(url)) {
            _isVideo = State(initialValue: kind == .video)
            _isGIF = State(initialValue: kind == .gif)
            _isLoadingType = State(initialValue: false)
        }
    }

    @State var isMirroring: Bool = false
    @State var mirrorStatus: MirrorStatus? = nil
    /// Whether the user has their own backup of this specific blob — i.e. its sha256
    /// is present in the local relay's Blossom store. Determined by a per-blob check in
    /// `updateMirrorStatus()`, not by the URL's host: media served from a shared public
    /// server the user happens to list as a mirror is NOT their backup.
    @State var isOnMirror: Bool = false
    @State var pendingDelete: MediaDeleteScope?
    @State private var showingNotes = false
    @State var deleteStatus: DeleteStatus? = nil

    enum MirrorStatus {
        case loading
        case success(String)
        case failed(String)
    }

    enum DeleteStatus {
        case loading
        case success
        /// Done, with something to say (a skipped own vault).
        case successNote(String)
        case failed(String)

        var successText: String {
            if case .successNote(let text) = self { return text }
            return "Deleted"
        }
    }

    private let logger = Logger(subsystem: "com.bitvora.haven", category: "media-viewer")

    var blossomService: BlossomService {
        BlossomService(configService: configService, nostrService: nostrService)
    }
    
    /// Under the zoom, the system's own swipe-down moves the photo; this
    /// reports how far it has been pulled.
    @StateObject private var zoomSwipe = ZoomSwipeWatch()

    /// The photo shrinks as you pull it down, so it reads as being put back.
    private var dragShrink: CGFloat {
        scale > 1 ? 1 : max(0.6, 1 - abs(offset.height) / 900)
    }

    private var controlsOpacity: Double {
        if isClosing { return 0 }
        if zoomPresented { return max(0, 1 - abs(zoomSwipe.pull) / 60) }
        return scale > 1 ? 1 : max(0, 1 - abs(offset.height) / 150)
    }

    private var backdropOpacity: Double {
        if isClosing { return 0 }
        // The black goes first, so only the photo travels into the post.
        if zoomPresented { return max(0, 1 - abs(zoomSwipe.pull) / 120) }
        return max(0.1, 1.0 - (abs(offset.height) / 500.0))
    }

    /// Which way a drag at rest scale is going, decided on its first ~10pt
    /// and kept: a sideways page swipe that drifts must not move the photo.
    private enum DragAxis { case undecided, vertical, horizontal }
    @State private var dragAxis: DragAxis = .undecided

    var body: some View {
        ZStack {
            Color.black
                // Under the zoom the cover is see-through, so the post shows
                // through as you pull the photo away.
                .opacity(backdropOpacity)
                .ignoresSafeArea()
                .background { if zoomPresented { ZoomSwipeProbe(watch: zoomSwipe) } }
            
            Group {
                if let custom = extras?.customPage(url) {
                    custom
                } else if isLoadingType {
                    ProgressView().tint(.white)
                } else if isVideo {
                    // Only the page on screen gets a player. The pager builds
                    // the next page early, and its player took the turn from
                    // the clip being watched.
                    if isOnScreen {
                        FullScreenVideoPlayer(url: url, onPiPStart: { performDismiss() })
                    } else {
                        Color.black
                    }
                } else if isGIF {
                    AnimatedImage(url: url, contentMode: .fit, shouldAnimate: true)
                } else {
                    MediaViewerPhoto(url: url)
                }
            }
            // The screen's own note for the file, for the mesh fallback.
            .transformEnvironment(\.meshMediaNote) { note in
                if let own = extras?.meshNote(url) { note = own }
            }
            // Zoomed in, a drag pans the clip instead of seeking it.
            .environment(\.videoZoomed, scale > 1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .scaleEffect(scale * dragShrink)
            .offset(offset)
            .gesture(
                MagnificationGesture()
                    .onChanged { value in
                        let delta = value / lastScale
                        lastScale = value
                        scale *= delta
                    }
                    .onEnded { _ in
                        lastScale = 1.0
                        if scale < 1.0 {
                            withAnimation(Motion.snapBack) {
                                scale = 1.0
                                offset = .zero
                            }
                            // The next pan starts from here, not from the last one.
                            lastOffset = .zero
                        }
                    }
            )
            // Under the zoom the system's swipe-down closes the viewer and
            // carries the photo into its spot in one motion. A drag here
            // stops that swipe from starting, so it only pans a zoomed-in
            // photo.
            .simultaneousGestureIf(
                enableDragDismiss && (!zoomPresented || scale > 1),
                DragGesture()
                    .onChanged { value in
                        if scale > 1.0 {
                            offset = CGSize(
                                width: lastOffset.width + value.translation.width,
                                height: lastOffset.height + value.translation.height
                            )
                        } else {
                            // Swipe to dismiss tracking - ONLY vertical when not zoomed
                            // This allows simultaneous gesture in parent TabView to handle horizontal page swiping.
                            let t = value.translation
                            if dragAxis == .undecided, hypot(t.width, t.height) > 10 {
                                dragAxis = abs(t.height) > abs(t.width) ? .vertical : .horizontal
                            }
                            if dragAxis == .vertical {
                                offset = CGSize(width: 0, height: t.height)
                            }
                        }
                    }
                    .onEnded { value in
                        defer { dragAxis = .undecided }
                        if scale > 1.0 {
                            lastOffset = offset
                        } else if dragAxis == .vertical {
                            // Close when it is pulled far enough, or flicked
                            // on in the same direction — pulling down and
                            // pushing back up does not close it.
                            let pulled = value.translation.height
                            let carried = value.predictedEndTranslation.height
                            let sameWay = (pulled >= 0) == (carried >= 0)
                            if sameWay && (abs(pulled) > 100 || abs(carried) > 260) {
                                withAnimation(Motion.dismiss) {
                                    isClosing = true
                                }
                                performDismiss()
                            } else {
                                // Spring back carrying the finger's speed.
                                // initialVelocity is in "whole distance per
                                // second" toward zero, so divide by the signed
                                // distance still to travel.
                                let distance = offset.height == 0 ? 1 : offset.height
                                let release = -value.velocity.height / distance
                                withAnimation(.interpolatingSpring(stiffness: 260, damping: 26, initialVelocity: release)) {
                                    offset = .zero
                                    lastOffset = .zero
                                }
                            }
                        }
                    }
            )
            .onTapGesture(count: 2) {
                withAnimation(Motion.moving(Motion.snapBack)) {
                    if scale > 1.0 {
                        scale = 1.0
                        offset = .zero
                        lastOffset = .zero
                    } else {
                        scale = 2.0
                    }
                }
            }
            .onAppear {
                detectType()
            }
            .onChange(of: isOnScreen) { _, showing in
                // Slid away: the clip stops there, not muted and out of sight.
                guard !showing, isVideo, !PiPManager.shared.isShowing(url) else { return }
                VideoPlayerCache.shared.storedPlayer(for: url)?.pause()
            }
            
            VStack {
                HStack {
                    if !isLoadingType {
                        VStack(alignment: .leading, spacing: 8) {
                            actionBar()
                            extras?.badge?(url)
                        }
                        .padding(.leading, 16)
                        .padding(.vertical, 20)
                    }
                    Spacer()
                    Button {
                        performDismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.appSystem(size: 32))
                            .foregroundColor(.white.opacity(0.8))
                            .padding(.vertical, 20)
                            .padding(.horizontal, 16)
                            .shadow(radius: 4)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()

                if extras?.notes != nil {
                    // Tap, or swipe up on it. A swipe on the photo itself is
                    // the zoom's close, so the grabber carries the swipe up.
                    MediaViewerNoteGrabber(title: "Notes") { showingNotes = true }
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 12).onEnded { value in
                                if value.translation.height < -24 { showingNotes = true }
                            }
                        )
                        .padding(.bottom, 24)
                }
            }
            // The buttons get out of the way as soon as you pull, like Photos.
            .opacity(controlsOpacity)
            .allowsHitTesting(offset == .zero || scale > 1.0)

            if let status = mirrorStatus {
                mirrorStatusView(status)
            }

            if let status = deleteStatus {
                deleteStatusView(status)
            }
        }
        .sheet(isPresented: $showingNotes) {
            MediaNotesSheet(notes: extras?.notes?(url) ?? []) { id in
                showingNotes = false
                extras?.onOpenNote?(id)
            }
            .environmentObject(nostrService)
        }
        .confirmMediaDelete($pendingDelete, hash: extractSHA256FromURL()) { scope in
            // A screen with its own list deletes with its own tidy-up.
            if let onDelete = extras?.onDelete {
                onDelete(url, scope)
                return
            }
            switch scope {
            case .mirrors: deleteFromMirrorsTapped()
            case .everywhere: deleteEverywhereTapped()
            }
        }
        .task(id: url) {
            updateMirrorStatus()
        }
        #if os(iOS)
        .landscapeSlot(held: holdsLandscape, closing: closingNow)
        #endif
    }

    private var closingNow: Bool { isClosing || closeStarted || zoomSwipe.isClosing }

    /// Only a clip on screen may turn the phone; photos stay upright.
    private var holdsLandscape: Bool {
        LandscapeCount.pageHolds(isClip: isVideo, isOnScreen: isOnScreen, isClosing: closingNow)
    }

    func performDismiss() {
        closeStarted = true
        if let onDismiss = onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }
    
    private func detectType() {
        let hint = extras?.mimeHint(url)
        if let kind = MediaKindResolver.cachedKind(for: url, mimeHint: hint) {
            apply(kind)
            isLoadingType = false
            return
        }
        isLoadingType = true
        Task { @MainActor in
            apply(await MediaKindResolver.kind(for: url, mimeHint: hint))
            isLoadingType = false
        }
    }

    private func apply(_ kind: MediaKind) {
        isVideo = kind == .video
        isGIF = kind == .gif
    }
    
    private var failureView: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.appSystem(size: 40))
                .foregroundColor(.orange)
            Text("Failed to load image")
                .foregroundColor(.white)
                .font(.appHeadline)
            Text(url.absoluteString)
                .foregroundColor(.secondary)
                .font(.appCaption)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
        }
    }

}
