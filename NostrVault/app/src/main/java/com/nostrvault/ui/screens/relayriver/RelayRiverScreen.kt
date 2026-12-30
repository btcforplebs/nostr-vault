package com.nostrvault.ui.screens.relayriver

import android.widget.Toast
import androidx.activity.compose.BackHandler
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
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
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
import androidx.compose.ui.platform.LocalContext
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
import com.nostrvault.relay.RelayMatrix
import com.nostrvault.ui.components.FloatingPillButton
import com.nostrvault.ui.components.GlassPill
import com.nostrvault.ui.components.SpaceBase
import com.nostrvault.ui.components.SpaceBrush
import com.nostrvault.ui.components.WebSideFlip
import com.nostrvault.ui.navigation.DeepLinkTarget
import com.nostrvault.ui.navigation.DockHoldMenuRow
import com.nostrvault.ui.navigation.DockHoldRow
import com.nostrvault.ui.navigation.DockMenuPopup
import com.nostrvault.ui.navigation.DockScreen
import com.nostrvault.ui.navigation.FloatingButtonRow
import com.nostrvault.ui.navigation.FloatingNavBarInset
import com.nostrvault.ui.navigation.MyRelaysPanel
import com.nostrvault.ui.navigation.PendingDeepLink
import com.nostrvault.ui.navigation.RelayChatsVisit
import com.nostrvault.ui.navigation.Screen
import com.nostrvault.ui.navigation.WebSide
import com.nostrvault.ui.theme.Motion
import com.nostrvault.ui.theme.MotionCard
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.runFrameClock
import kotlinx.coroutines.flow.Flow

/**
 * Between frames with no finger on it: under two frames of a 60 Hz screen, so
 * the next one lands on the second (30 fps).
 */
private const val IDLE_FRAME_MS = 28L

/** How much of the top the place menu covers, under the status bar. */
private val MENU_HEIGHT = 56.dp

/**
 * Your relays as a river, the Web of Trust's sister: notes come in at the top,
 * run into your own shape in the middle with your group relays on both sides, and
 * your posts go out at the bottom. A tap on the middle opens it to show your
 * devices. Each dot in a stream is someone you follow; the bright ones that
 * move are real notes arriving. A tap on a relay opens its card, whose buttons
 * act on it; + adds one, and My Relays opens the Relays page, whose Save all of
 * them go through ([RiverRelaySave]). It is the WoT tab's other side
 * ([WebSide]). iOS `RelayRiverView`.
 */
@Composable
fun RelayRiverScreen(
    /** Taps on the tab while it is showing: back to the whole river. */
    reselects: Flow<*>,
    /** Flips the tab to your web of trust. */
    onFlip: () -> Unit,
    /** Shows the Feed tab, once it is on a relay's feed. */
    onOpenFeed: () -> Unit,
    viewModel: RelayRiverViewModel = hiltViewModel(),
) {
    val tablet = LocalConfiguration.current.smallestScreenWidthDp >= 600
    val scene = remember { RiverScene() }
    val loaded by viewModel.map.collectAsStateWithLifecycle()
    val map = loaded ?: remember { RiverMap() }
    var size by remember { mutableStateOf(Size.Zero) }
    var picked by remember { mutableStateOf<RiverPick?>(null) }
    val lifecycle by LocalLifecycleOwner.current.lifecycle.currentStateAsState()
    var myRelaysOpen by remember { mutableStateOf(false) }
    /** The + sheet is open, on this address ("" for a new one). */
    var adding by remember { mutableStateOf<String?>(null) }
    var removing by remember { mutableStateOf<RiverPick?>(null) }
    val context = LocalContext.current
    val say = { text: String -> Toast.makeText(context, text, Toast.LENGTH_SHORT).show() }
    // False behind another tab, My Relays, a sheet, another app or the lock screen: nothing is read, heard or drawn.
    val running = lifecycle.isAtLeast(Lifecycle.State.RESUMED) && !myRelaysOpen && adding == null && removing == null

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
        runFrameClock({ scene.awake }, scene::resume, { if (scene.quick) 0 else IDLE_FRAME_MS }, scene::tick)
    }

    val pick = { to: RiverPick? -> picked = to; scene.touch() }
    val go = { to: RiverPlace -> picked = null; scene.fly(to, size) }
    // Zoomed out until the middle closed: a device's card goes with it.
    LaunchedEffect(scene.open) { if (!scene.open && picked is RiverPick.Device) pick(null) }
    // Its relay left the river, as after Edit: the card goes, and My Relays comes back.
    LaunchedEffect(map) { picked?.let { if (RiverCardWords.of(it, map) == null) pick(null) } }
    val act = { on: RiverPick, name: String, action: RiverAction ->
        val id = on.relayId
        if (id != null) when (action) {
            RiverAction.MESSAGES -> RelayChatsVisit.open(id)
            RiverAction.FEED -> if (viewModel.openFeed(id, name)) onOpenFeed() else say(RiverRelayEdit.Words.NO_FEED)
            RiverAction.EDIT -> myRelaysOpen = true
            RiverAction.REMOVE -> removing = on
            RiverAction.ADD -> adding = viewModel.addressOf(id)
        }
    }
    val goHome by rememberUpdatedState { go(RiverPlace.ALL) }
    LaunchedEffect(reselects) { reselects.collect { goHome() } }
    BackHandler(enabled = scene.open) { go(RiverPlace.ALL) }
    BackHandler(enabled = picked != null) { pick(null) }

    Box(Modifier.fillMaxSize().background(SpaceBase).background(SpaceBrush).onSizeChanged { size = it.toSize() }) {
        River(scene, map, loaded != null, picked, onPick = pick, onGo = go)
        // Laid out as the globe's bar (WotTopBar), so the flip is in the same spot.
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .fillMaxWidth()
                .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal))
                .padding(horizontal = 12.dp, vertical = 8.dp)
                .heightIn(min = 48.dp),
        ) {
            PlaceMenu(scene.place, map, onGo = go)
            Spacer(Modifier.weight(1f))
            GlassPill {
                IconButton(onClick = { adding = "" }, modifier = Modifier.size(40.dp)) {
                    Icon(Icons.Filled.Add, contentDescription = RiverRelayEdit.Words.ADD_TITLE, tint = SecondaryText, modifier = Modifier.size(22.dp))
                }
                WebSideFlip(WebSide.TRUST, onFlip)
            }
        }
        // Where WoT has My Web; it steps aside for a card, as there.
        if (picked == null) FloatingPillButton(
            NostrVaultIcons.SettingsRelays, "My Relays", "My Relays, opens your relay lists",
            onClick = { myRelaysOpen = true },
            modifier = Modifier.align(Alignment.BottomEnd).padding(end = 20.dp, bottom = FloatingButtonRow.rowBottom),
        )
        MotionCard(
            picked?.let { at -> RiverCardWords.of(at, map)?.let { at to it } },
            Modifier
                .align(Alignment.BottomCenter)
                .padding(start = 16.dp, end = 16.dp, bottom = FloatingNavBarInset.height.value + 12.dp),
        ) { (at, words) ->
            RiverCard(
                words,
                onAction = { act(at, words.title, it) },
                // As a group's notification does: its chat over Messages, so Back lands there.
                onGroup = { PendingDeepLink.post(DeepLinkTarget(Screen.GroupChat.createRoute(it), overTab = Screen.DMInbox.route)) },
                onClose = { pick(null) },
            )
        }
    }
    if (myRelaysOpen) MyRelaysPanel(onClose = { myRelaysOpen = false })
    adding?.let { address ->
        RiverAddSheet(address, onAdded = { adding = null; say(RiverRelayEdit.Words.added(it)) }, onDismiss = { adding = null })
    }
    removing?.relayId?.let { id ->
        RiverRemoveDialog(
            id,
            followed = map.sources.any { it.id == id && it.people.isNotEmpty() },
            // Its card may be about a stream that is gone.
            onRemoved = { removing = null; pick(null); say(RiverRelayEdit.Words.removed(RelayMatrix.label(id))) },
            onDismiss = { removing = null },
        )
    }
}

/** The canvas and its gestures: a finger moves it, two pinch, a tap picks or opens the middle, a double-tap goes in or back out. */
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
    painter.vault = rememberVectorPainter(DockScreen.VAULT.icon)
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
                        else if (scene.hit(at, area, density) == RiverPick.Unit) onGo(RiverPlace.DEVICES)
                        else {
                            camera.fly(camera.world(at, area), camera.zoom * 2.2f, animated = !scene.reduceMotion)
                            scene.touch()
                        }
                    },
                    onTap = { at ->
                        val hit = scene.hit(at, size.toSize(), density)
                        if (hit != null) haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                        when {
                            hit == RiverPick.Unit -> onGo(RiverPlace.DEVICES)
                            // Away from the opened middle: back to the whole river.
                            hit == null && scene.open && !scene.onUnit(at, size.toSize()) -> onGo(RiverPlace.ALL)
                            else -> {
                                if (scene.open && hit != null && hit !is RiverPick.Device) scene.close()
                                onPick(hit)
                            }
                        }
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
                        CustomAccessibilityAction("${device.name}, ${device.status}") { onGo(RiverPlace.DEVICES); onPick(RiverPick.Device(device.id)); true }
                    } + map.outlets.take(8).map { outlet ->
                        CustomAccessibilityAction("Posting to ${outlet.name}") { onPick(RiverPick.Outlet(outlet.id)); true }
                    } + map.sources.filter { it.mine && !it.postsHere }.take(4).map { source ->
                        CustomAccessibilityAction("Reading from ${source.name}") { onPick(RiverPick.Source(source.id)); true }
                    } + map.groupRelays.map { relay ->
                        CustomAccessibilityAction(relay.name) { onPick(RiverPick.GroupRelay(relay.id)); true }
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
    // As it was when the list opened: a row that comes in while relays load would move the one under a finger.
    val listed = remember(expanded) { map }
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
                RiverPlace.entries.filter { it.shows(listed) }.forEach { row ->
                    DockHoldMenuRow(DockHoldRow(row.icon, row.menuTitle, current = row == place, subtitle = row.detail(listed)), hovered = false) {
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
