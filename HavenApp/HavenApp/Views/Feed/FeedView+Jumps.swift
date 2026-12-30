import SwiftUI

/// The feed's own moves other than the tap that opens a post
/// (`FeedTapOpen`): to the top, and a thread's fold. All of them are asked
/// for at `MotionStage.feed`, so a new one takes over from the one before
/// it and regrouping waits until the list rests.
extension FeedView {
    /// Before a jump to the top: the threads sorted by latest activity, now,
    /// so what is up there is in place before the list sets off. Asked for
    /// again on the way, they stay as they are until it has arrived.
    func resortForJump() {
        resortThreads(immediate: !MotionStage.feed.isJumping)
    }

    /// To the top: the Feed tab, a New Posts pill, a triple tap. On the next
    /// frame: a list whose posts change in the same one keeps the reader's
    /// place and drops the scroll.
    func jumpToTop(_ proxy: ScrollViewProxy) {
        let stage = MotionStage.feed, lines = threadLineTops
        lines.foldHold.release()
        stage.jump {
            NextFrame.run {
                // A finger may have come down on it meanwhile.
                guard stage.isJumping, FeedStayPut.scrollsToTop(offset: lines.listOffset) else { return }
                withAnimation(Motion.tapOpen) { proxy.scrollTo("top", anchor: .top) }
            }
        }
    }

    /// A load has ended: back on the top edge, if the reader is still at the
    /// top once nothing moves the list.
    func settleAtTop(_ proxy: ScrollViewProxy) {
        MotionStage.feed.whenResting {
            guard FeedStayPut.scrollsToTopAfterLoad(isAtTop: isAtTop) else { return }
            jumpToTop(proxy)
        }
    }

    /// Show, or Show fewer, on a thread card. What was tapped stays put:
    /// - Show: the earlier replies come in from the button's place down.
    /// - Show fewer sits at the card's end, with the lines it folds above it.
    ///   The end is held where it is on screen and they close down onto it.
    ///   Without that the card left the screen and the next posts took its place.
    ///
    /// Tapped again while it runs, it goes back the way it came.
    func fold(_ rootId: String, isOpen: Bool, closesOpen: Bool, proxy: ScrollViewProxy) {
        let lines = threadLineTops, hold = lines.foldHold, stage = MotionStage.feed
        hold.begin(rootId, isOpen: isOpen, contentTop: lines.contentTop, turnsAround: stage.isMoving,
                   scroll: placeList(proxy), arrived: restList(proxy, on: rootId))
        // Cards that waited above the hidden post land once the fold is over.
        if closesOpen, rowStore.aboveOpenWaits {
            rowStore.foldedLineId = feedThreads.first { $0.rootId == rootId }?.entries.last?.note.id
        }
        stage.move {
            hold.run(isOpen: isOpen)
            if closesOpen { expandedNoteId = nil }
            if isOpen { expandedThreadIds.insert(rootId) } else { expandedThreadIds.remove(rootId) }
        }
    }

    /// Before the cards regroup at rest: an open post on screen stays where it
    /// is. iOS 26.5 put it off the screen when a card came in above it. So does
    /// the end of a thread whose open post "Show fewer" just hid.
    func holdOpenPost() {
        let lines = threadLineTops
        guard let id = heldLineId, let top = lines.contentTops[id], MotionStage.feed.isResting,
              FeedStayPut.holdsOpenPost(top: lines.contentTop + top, height: expandedNoteId == nil ? 1 : lines.openHeight,
                                        viewportHeight: lines.viewportHeight, isAtTop: isAtTop) else { return }
        lines.foldHold.stay(id, at: lines.contentTop + top, lineTop: top)
    }

    /// The post the reader is with: the open one, else the last line of the
    /// thread that was just folded over it.
    var heldLineId: String? { expandedNoteId ?? rowStore.foldedLineId }

    /// After it: a refresh can move the open post's own card far away. The
    /// list goes to that card, and `holdOpenPost` puts the post back in place.
    func findOpenPost<CardID: Hashable>(in cardId: CardID?) {
        let lines = threadLineTops
        guard let id = heldLineId, let cardId else { return }
        NextFrame.run {
            guard lines.foldHold.hasLost(id), !MotionStage.feed.fingerIsDown else { return }
            lines.proxy?.scrollTo(cardId, anchor: .top)
        }
    }

    /// Ends a move on the line it was about. SwiftUI keeps a list where it was
    /// last told to go when posts come in above: measured from the list's top
    /// that is another post, measured from the line it is the same one.
    func restList(_ proxy: ScrollViewProxy, on noteId: String) -> () -> Void {
        let lines = threadLineTops
        return {
            guard let top = lines.contentTops[noteId], lines.viewportHeight > 0, !MotionStage.feed.fingerIsDown else { return }
            proxy.scrollTo(ThreadLineTops.anchorId(for: noteId),
                           anchor: UnitPoint(x: 0.5, y: (lines.contentTop + top) / lines.viewportHeight))
        }
    }

    /// Puts the top of the list's content at a height on screen, for one
    /// frame of a move. A finger on the list ends the move.
    func placeList(_ proxy: ScrollViewProxy) -> ThreadFoldHold.Scroll {
        let lines = threadLineTops
        lines.proxy = proxy
        return { top in
            guard lines.viewportHeight > 1 else { return }
            guard !MotionStage.feed.fingerIsDown else { return lines.foldHold.release() }
            // By the 1 pt mark at the list's top, the only one that is always
            // there. The anchor is a point in that mark too, hence the 1.
            proxy.scrollTo("top", anchor: UnitPoint(x: 0.5, y: top / (lines.viewportHeight - 1)))
        }
    }
}

/// On the list's content: where it is, for `fold` and so the stage knows the
/// list still moves. One reader for the whole list, not one per row.
struct FeedListPlace: ViewModifier {
    let lineTops: ThreadLineTops

    func body(content: Content) -> some View {
        content
            .coordinateSpace(.named(ThreadLineTops.contentSpace))
            .onGeometryChange(for: CGFloat.self) {
                $0.frame(in: .named(ThreadLineTops.coordinateSpace)).minY
            } action: {
                lineTops.contentTop = $0
                MotionStage.feed.moved()
            }
            .background { FoldSteps(hold: lineTops.foldHold) }
    }
}
