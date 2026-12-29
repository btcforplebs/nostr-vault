package com.nostrvault.ui.screens.relayriver

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateCentroid
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.vector.rememberVectorPainter
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.PointerInputScope
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.input.pointer.util.addPointerInputChange
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.unit.toSize
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.compose.currentStateAsState
import com.nostrvault.ui.components.GlassPill
import com.nostrvault.ui.components.SpaceBase
import com.nostrvault.ui.components.SpaceBrush
import com.nostrvault.ui.navigation.DockHoldMenuRow
import com.nostrvault.ui.navigation.DockHoldRow
import com.nostrvault.ui.navigation.DockMenuPopup
import com.nostrvault.ui.navigation.FloatingNavBarInset
import com.nostrvault.ui.theme.Motion
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import kotlin.math.max
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first

/**
 * Between frames with no finger on it: under two frames of a 60 Hz screen, so
 * the next one lands on the second (30 fps).
 */
private const val IDLE_FRAME_MS = 28L

/** How much of the top the place menu covers, under the status bar. */
private val MENU_HEIGHT = 56.dp

/**
 * Your relays as a river, the Web of Trust's sister: notes come in at the top,
 * pass your devices with your groups on both sides, and your posts go out at
 * the bottom. Each dot in a stream is someone you follow; the bright ones that
 * move are real notes arriving. Look only: it changes nothing. iOS `RelayRiverView`.
 */
@Composable
fun RelayRiverScreen(viewModel: RelayRiverViewModel = hiltViewModel()) {
    val tablet = LocalConfiguration.current.smallestScreenWidthDp >= 600
    val scene = remember { RiverScene() }
    val loaded by viewModel.map.collectAsStateWithLifecycle()
    val map = loaded ?: remember { RiverMap() }
    var size by remember { mutableStateOf(Size.Zero) }
    var picked by remember { mutableStateOf<RiverPick?>(null) }
    val lifecycle by LocalLifecycleOwner.current.lifecycle.currentStateAsState()
    // False behind another tab, another app or the lock screen: nothing is read, heard or drawn.
    val running = lifecycle.isAtLeast(Lifecycle.State.RESUMED)

    LaunchedEffect(map, size) { if (size.height > 0) scene.load(map, RiverLayout.worldWidth(size)) }
    LaunchedEffect(Unit) { Motion.reducedUpdates.collect { scene.reduceMotion = it } }
    LaunchedEffect(running, tablet) { if (running) viewModel.watch(tablet) }
    LaunchedEffect(running) {
        if (!running) return@LaunchedEffect
        try {
            for (arrival in viewModel.traffic.arrivals) scene.arrive(viewModel.traffic.take())
        } finally {
            scene.dropNotes()
        }
    }
    // The frame clock, as the globe's: runs while awake and on screen, then
    // sleeps until a touch, a note or new data wakes it.
    LaunchedEffect(running) {
        if (!running) return@LaunchedEffect
        scene.touch()
        while (true) {
            snapshotFlow { scene.awake }.first { it }
            scene.resume()
            while (scene.awake) {
                val started = withFrameNanos { scene.tick(it / 1e9); it }
                if (!scene.quick) delay(max(0L, IDLE_FRAME_MS - (System.nanoTime() - started) / 1_000_000))
            }
        }
    }

    val pick = { to: RiverPick? -> picked = to; scene.touch() }
    val go = { to: RiverPlace -> picked = null; scene.fly(to, size) }
    BackHandler(enabled = picked != null) { pick(null) }

    Box(Modifier.fillMaxSize().background(SpaceBase).background(SpaceBrush).onSizeChanged { size = it.toSize() }) {
        River(scene, map, loaded != null, picked, onPick = pick, onGo = go)
        PlaceMenu(scene.place, map, onGo = go, modifier = Modifier.statusBarsPadding().padding(horizontal = 12.dp, vertical = 8.dp))
        val words = picked?.let { RiverCardWords.of(it, map) }
        // Kept through the close animation.
        var last by remember { mutableStateOf<RiverCardWords?>(null) }
        if (words != null) last = words
        AnimatedVisibility(
            visible = words != null,
            enter = fadeIn(Motion.control()) + slideInVertically(Motion.control()) { it / 2 },
            exit = fadeOut(Motion.control()) + slideOutVertically(Motion.control()) { it / 2 },
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .padding(start = 16.dp, end = 16.dp, bottom = FloatingNavBarInset.height.value + 12.dp),
        ) {
            last?.let { RiverCard(it, onClose = { pick(null) }) }
        }
    }
}

/** The canvas and its gestures: a finger moves it, two pinch, a tap picks, a double-tap goes in or back out. */
@Composable
private fun River(
    scene: RiverScene,
    map: RiverMap,
    loaded: Boolean,
    picked: RiverPick?,
    onPick: (RiverPick?) -> Unit,
    onGo: (RiverPlace) -> Unit,
) {
    val text = rememberTextMeasurer(cacheSize = 512)
    val painter = remember(text) { RiverPainter(text) }
    painter.icons = map.devices.take(RiverLayout.MAX_DEVICES + 1).map { key(it.id) { rememberVectorPainter(it.icon) } }
    val topBar = with(LocalDensity.current) { WindowInsets.statusBars.getTop(this) + MENU_HEIGHT.toPx() }
    val haptic = LocalHapticFeedback.current
    Canvas(
        Modifier
            .fillMaxSize()
            .pointerInput(scene) {
                detectTapGestures(
                    onDoubleTap = { at ->
                        val camera = scene.camera
                        val area = size.toSize()
                        if (camera.heading.zoom > 3) onGo(RiverPlace.ALL)
                        else {
                            camera.fly(camera.world(at, area), camera.zoom * 2.2f, animated = !scene.reduceMotion)
                            scene.touch()
                        }
                    },
                    onTap = { at ->
                        val hit = scene.hit(at, size.toSize(), density)
                        if (hit != null) haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                        onPick(hit)
                    },
                )
            }
            .pointerInput(scene) { riverGestures(scene, onGo) }
            .clearAndSetSemantics {
                contentDescription = "Relay river"
                stateDescription = if (loaded) map.summary else "Loading"
                // Compose throws at 32 actions on one node (TrustGlobe).
                customActions = (
                    RiverPlace.entries.filter { it.shows(map) }.map { place ->
                        CustomAccessibilityAction(place.menuTitle) { onGo(place); true }
                    } + map.devices.take(RiverLayout.MAX_DEVICES + 1).map { device ->
                        CustomAccessibilityAction("${device.name}, ${device.status}") { onPick(RiverPick.Device(device.id)); true }
                    } + map.outlets.take(8).map { outlet ->
                        CustomAccessibilityAction("Posting to ${outlet.name}") { onPick(RiverPick.Outlet(outlet.id)); true }
                    } + map.groups.map { group ->
                        CustomAccessibilityAction(group.name) { onPick(RiverPick.Group(group.id)); true }
                    }
                ).take(31)
            },
    ) {
        // Read here, so a frame redraws the canvas and recomposes nothing.
        scene.frame
        painter.draw(this, scene, picked, topBar)
    }
}

private suspend fun PointerInputScope.riverGestures(scene: RiverScene, onGo: (RiverPlace) -> Unit) = awaitEachGesture {
    val down = awaitFirstDown(requireUnconsumed = false)
    // The first finger only, release included, so a pause before lifting throws nothing.
    val tracker = VelocityTracker()
    tracker.addPointerInputChange(down)
    val from = scene.place
    var moving = false
    var pinched = false
    var travel = Offset.Zero
    val area = size.toSize()
    try {
        while (true) {
            val event = awaitPointerEvent()
            event.changes.firstOrNull { it.id == down.id }?.let { tracker.addPointerInputChange(it) }
            val pressed = event.changes.count { it.pressed }
            if (pressed == 0) break
            val pan = event.calculatePan()
            travel += pan
            if (pressed > 1) pinched = true
            if (!moving) moving = pressed > 1 || travel.getDistance() > viewConfiguration.touchSlop
            if (!moving) continue
            scene.touching = true
            val camera = scene.camera
            val width = scene.layout.width
            if (pressed > 1) {
                val at = event.calculateCentroid(useCurrent = true)
                val before = event.calculateCentroid(useCurrent = false)
                if (at != Offset.Unspecified && before != Offset.Unspecified) {
                    camera.pinch(camera.zoom * event.calculateZoom(), camera.world(before, area), at, area, width)
                }
            } else {
                camera.drag(pan, area, width)
            }
            event.changes.forEach { if (it.positionChanged()) it.consume() }
            scene.touch()
        }
        if (moving && !pinched) {
            val v = tracker.calculateVelocity()
            // Where the finger was heading, about as far as iOS predicts it.
            RiverPlace.swipe((travel + Offset(v.x, v.y) * 0.25f) / density, from, scene.map)?.let(onGo)
        }
    } finally {
        scene.touching = false
        scene.touch()
    }
}

/** The WOT tab's layer pill, for the river's places. */
@Composable
private fun PlaceMenu(place: RiverPlace, map: RiverMap, onGo: (RiverPlace) -> Unit, modifier: Modifier = Modifier) {
    var expanded by remember { mutableStateOf(false) }
    Box(modifier) {
        GlassPill(
            horizontalArrangement = Arrangement.Start,
            modifier = Modifier
                .clip(CircleShape)
                .clickable(onClickLabel = "Pick a part of the river to go to") { expanded = true }
                .semantics { contentDescription = "Showing: ${place.title}" },
        ) {
            Box(Modifier.padding(start = 1.dp, top = 3.dp, bottom = 3.dp).size(30.dp), contentAlignment = Alignment.Center) {
                Icon(place.icon, contentDescription = null, tint = PrimaryText, modifier = Modifier.size(17.dp))
            }
            Spacer(Modifier.width(6.dp))
            Text(place.title, color = PrimaryText, fontSize = 17.sp, fontWeight = FontWeight.Bold, maxLines = 1)
            Icon(NostrVaultIcons.ChevronDown, contentDescription = null, tint = PrimaryText, modifier = Modifier.size(14.dp))
            Spacer(Modifier.width(2.5.dp))
        }
        DockMenuPopup(expanded, onDismiss = { expanded = false }, closeLabel = "Close the list") {
            Column {
                RiverPlace.entries.filter { it.shows(map) }.forEach { row ->
                    DockHoldMenuRow(DockHoldRow(row.icon, row.menuTitle, current = row == place, subtitle = row.detail(map)), hovered = false) {
                        expanded = false
                        onGo(row)
                    }
                }
            }
        }
    }
}

/** The row's second line: how many are there. */
private fun RiverPlace.detail(map: RiverMap): String? = when (this) {
    RiverPlace.COMING_IN -> RiverMap.count(map.sources.count { it.flows }, "relay", "relays")
    RiverPlace.DEVICES -> RiverMap.count(map.devices.size, "device", "devices")
    RiverPlace.GOING_OUT -> RiverMap.count(map.outlets.size, "relay", "relays")
    else -> null
}
