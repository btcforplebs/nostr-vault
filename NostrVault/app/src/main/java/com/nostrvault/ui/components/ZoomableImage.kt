package com.nostrvault.ui.components

import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateCentroidSize
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import coil.compose.AsyncImage
import coil.request.ImageRequest
import com.nostrvault.fips.meshAuthor as withMeshAuthor
import kotlin.math.abs

/**
 * Zoomable image for the media viewers: a [ZoomableBox] around the picture.
 */
@Composable
fun ZoomableImage(
    model: Any?,
    contentDescription: String?,
    modifier: Modifier = Modifier,
    onScaleChanged: ((Float) -> Unit)? = null,
    onVerticalDrag: ((Float) -> Unit)? = null,
    onVerticalDragEnd: ((Float) -> Unit)? = null,
    onLongPress: (() -> Unit)? = null,
    meshAuthor: String? = null,
) {
    val context = LocalContext.current
    ZoomableBox(
        modifier = modifier,
        onScaleChanged = onScaleChanged,
        onVerticalDrag = onVerticalDrag,
        onVerticalDragEnd = onVerticalDragEnd,
        onLongPress = onLongPress,
    ) {
        androidx.compose.foundation.layout.Box(Modifier.fillMaxSize()) {
        AsyncImage(
            model = ImageRequest.Builder(context)
                .data(model)
                // A photo whose URL fails is read from its author's vault over the mesh, as in the feed.
                .withMeshAuthor(meshAuthor)
                // A locked DM photo opens here at any size up to the cap (the thread only shows small ones).
                .setParameter(com.nostrvault.service.DMFileLoader.FULL, true, memoryCacheKey = null)
                // The feed's smaller copy, already in memory, stands in while
                // the full image loads — so the zoom from the feed never flies
                // an empty frame.
                .apply { (model as? String)?.let { placeholderMemoryCacheKey(it) } }
                .crossfade(true)
                .build(),
            contentDescription = contentDescription,
            contentScale = ContentScale.Fit,
            modifier = Modifier.fillMaxSize(),
        )
        MeshMediaStatusOverlay(url = model as? String, modifier = Modifier.matchParentSize())
        }
    }
}

/**
 * The media viewers' page gestures around [content], the same for a photo,
 * a video and an audio page (iOS `FeedMediaViewer` applies one set to all):
 *
 * - Pinch-to-zoom (1.0x to 3.0x) and double-tap between 1.0x and 2.0x, when [zoomable]
 * - Pan when zoomed with boundary clamping
 * - Releases horizontal gestures to HorizontalPager at 1.0x scale
 * - Releases horizontal gestures at zoom-pan edge for pager page change
 * - Reports vertical drag offset when at 1.0x for drag-to-dismiss
 * - [onTap] and [onLongPress], when given
 *
 * The box is the page's one reader of taps: [onTap] fires only once a tap is
 * known not to be the first of a double tap, and a long press is never also
 * a tap. So [content] must not take taps of its own over its whole area (a
 * video page hands the player's controls toggle up as [onTap]); its buttons
 * and seek bar consume theirs, so they never count here. Zoom resets when
 * [zoomable] turns false (a video going into picture-in-picture must not
 * carry the zoom into the window).
 *
 * All transforms are GPU-composited via graphicsLayer (zero extra bitmap allocation).
 */
@Composable
fun ZoomableBox(
    modifier: Modifier = Modifier,
    zoomable: Boolean = true,
    onScaleChanged: ((Float) -> Unit)? = null,
    onVerticalDrag: ((Float) -> Unit)? = null,
    onVerticalDragEnd: ((Float) -> Unit)? = null,
    onLongPress: (() -> Unit)? = null,
    onTap: (() -> Unit)? = null,
    content: @Composable BoxScope.() -> Unit,
) {
    val currentOnLongPress by rememberUpdatedState(onLongPress)
    val currentOnTap by rememberUpdatedState(onTap)
    val scope = rememberCoroutineScope()

    val zoomState = remember { ZoomBoxState() }

    // Report scale changes to parent, a spring's as well as a finger's.
    val currentOnScaleChanged by rememberUpdatedState(onScaleChanged)
    LaunchedEffect(zoomState) {
        snapshotFlow { zoomState.scale }.collect { currentOnScaleChanged?.invoke(it) }
    }

    // Out of zoom when it is turned off (picture-in-picture).
    LaunchedEffect(zoomable) {
        if (!zoomable) zoomState.reset()
    }

    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .onSizeChanged { zoomState.containerSize = it }
            // Tap, double-tap to zoom and long press. Keyed so a page without
            // a long-press or tap action never waits on one.
            .pointerInput(onLongPress != null, onTap != null, zoomable) {
                detectTapGestures(
                    onLongPress = if (onLongPress != null) { _ -> currentOnLongPress?.invoke() } else null,
                    onDoubleTap = if (zoomable) { tapOffset -> zoomState.toggleZoom(tapOffset, scope) } else null,
                    onTap = if (onTap != null) { _ -> currentOnTap?.invoke() } else null,
                )
            }
            // Pinch-to-zoom and pan
            .pointerInput(zoomable) {
                awaitEachGesture {
                    var zoom = 1f
                    var pastTouchSlop = false
                    val touchSlop = viewConfiguration.touchSlop
                    // A one-finger drag at 1x picks its direction once, after
                    // touch slop, and keeps it: a sideways page swipe that
                    // wobbles must never turn into drag-to-close.
                    var dragAxis: DragAxis? = null
                    var slopTravel = Offset.Zero
                    // Travel on a picture a spring is still moving: past the
                    // slop it is a drag and takes over; under it, a tap.
                    var grabTravel = Offset.Zero

                    awaitFirstDown(requireUnconsumed = false)

                    do {
                        val event = awaitPointerEvent()
                        val canceled = event.changes.any { it.isConsumed }
                        if (canceled) break

                        if (event.changes.size >= 2 && zoomable) {
                            // Multi-touch: pinch-to-zoom + pan
                            val zoomChange = event.calculateZoom()
                            val panChange = event.calculatePan()

                            if (!pastTouchSlop) {
                                zoom *= zoomChange
                                val centroidSize = event.calculateCentroidSize(useCurrent = false)
                                if (abs(1 - zoom) * centroidSize > touchSlop) {
                                    pastTouchSlop = true
                                }
                            }

                            if (pastTouchSlop) {
                                zoomState.pinch(zoomChange, panChange)

                                event.changes.forEach { if (it.positionChanged()) it.consume() }
                            }
                        } else if (event.changes.size == 1) {
                            // Single finger: pan when zoomed, or vertical drag for dismiss
                            val change = event.changes.first()
                            if (change.positionChanged()) {
                                val pan = change.position - change.previousPosition
                                if (zoomState.isZoomed) {
                                    // Panning zoomed image
                                    if (zoomState.isAnimating) {
                                        grabTravel += pan
                                        if (grabTravel.getDistance() <= touchSlop) continue
                                    }
                                    val mx = zoomState.maxOffsetX()

                                    // If at horizontal edge dragging further, don't consume
                                    // so HorizontalPager can handle page swipe
                                    val atLeftEdge = zoomState.offsetX >= mx - 1f && pan.x > 0
                                    val atRightEdge = zoomState.offsetX <= -mx + 1f && pan.x < 0

                                    if (!atLeftEdge && !atRightEdge) {
                                        zoomState.pan(pan)
                                        change.consume()
                                    }
                                } else {
                                    // At 1.0x: vertical drags close, horizontal ones
                                    // are left to the pager for the whole gesture.
                                    if (dragAxis == null) {
                                        slopTravel += pan
                                        dragAxis = decideDragAxis(slopTravel, touchSlop)
                                    }
                                    if (dragAxis == DragAxis.Vertical) {
                                        onVerticalDrag?.invoke(pan.y)
                                        change.consume()
                                    }
                                }
                            }
                        }
                    } while (event.changes.any { it.pressed })

                    // Gesture ended: back inside the edges, or up to 1x.
                    zoomState.settle(scope)

                    // Notify parent that vertical drag ended (for dismiss decision)
                    onVerticalDragEnd?.invoke(0f)
                }
            }
            .graphicsLayer {
                scaleX = zoomState.scale
                scaleY = zoomState.scale
                translationX = zoomState.offsetX
                translationY = zoomState.offsetY
            },
    ) {
        content()
    }
}

internal enum class DragAxis { Horizontal, Vertical }

/**
 * The direction a one-finger drag at 1x commits to, or null while its total
 * travel is still inside [touchSlop]. Vertical needs to clearly dominate;
 * anything else is a page swipe.
 */
internal fun decideDragAxis(travel: Offset, touchSlop: Float): DragAxis? {
    if (travel.getDistance() <= touchSlop) return null
    return if (abs(travel.y) > abs(travel.x) * 1.5f) DragAxis.Vertical else DragAxis.Horizontal
}
