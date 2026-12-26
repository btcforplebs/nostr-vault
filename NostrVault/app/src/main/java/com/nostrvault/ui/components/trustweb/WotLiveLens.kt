package com.nostrvault.ui.components

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import com.nostrvault.data.model.WotLiveSession
import com.nostrvault.service.WotLiveLensService
import dagger.hilt.EntryPoint
import dagger.hilt.InstallIn
import dagger.hilt.android.EntryPointAccessors
import dagger.hilt.components.SingletonComponent
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

@EntryPoint
@InstallIn(SingletonComponent::class)
internal interface WotLiveLensEntryPoint {
    fun wotLiveLensService(): WotLiveLensService
}

@Composable
internal fun rememberWotLiveLens(): WotLiveLensService {
    val context = LocalContext.current
    return remember(context) {
        EntryPointAccessors.fromApplication(context.applicationContext, WotLiveLensEntryPoint::class.java).wotLiveLensService()
    }
}

/**
 * The WOT tab's live rings (Logen, 2026-12-19, always on): people on your web
 * who are live, at any hop, have a ring, red in a stream and purple in a
 * HiveTalk room. Their face is the size of everyone else's and the ring is
 * still (Logen, 2026-12-23): the globe draws it with the face ([GlobeScene],
 * [GlobeHopSphereLayer]). iOS `WotLiveLens`.
 */
internal object WotLiveLens {
    /** A true purple: the app's own follows its accent. */
    private val RoomPurple = Color(0.66f, 0.40f, 1f)

    fun color(kind: WotLiveSession.Kind): Color = if (kind == WotLiveSession.Kind.ROOM) RoomPurple else Color.Red

    /** Everyone live and their ring's colour. In both: the stream's. */
    fun rings(sessions: List<WotLiveSession>): Map<String, Color> {
        val out = HashMap<String, Color>()
        for (session in sessions) for (key in session.members) {
            if (key !in out || session.kind == WotLiveSession.Kind.STREAM) out[key] = color(session.kind)
        }
        return out
    }
}

/**
 * A live person's ring: a line a fifth of the face's radius, a little heavier
 * than a face's own. Inside the edge: a face that is partly see-through is
 * drawn in a buffer its own size, which cut a ring reaching past it flat.
 */
internal fun Modifier.wotLiveRing(color: Color): Modifier = drawWithContent {
    drawContent()
    val radius = size.minDimension / 2
    val line = radius * 0.2f
    drawCircle(color, radius - line / 2, style = Stroke(line))
}

/**
 * Who is live and their ring's colour. Asks while [active] (the WOT tab's globe
 * on screen and uncovered); [web] is read again when [key] changes, so whoever
 * is live among people who just loaded gets their ring right then.
 */
@Composable
internal fun rememberWotLiveRings(active: Boolean, key: Any?, web: () -> Set<String>): Map<String, Color> {
    val lens = rememberWotLiveLens()
    LaunchedEffect(lens, active, key) {
        if (active) lens.setWeb(withContext(Dispatchers.Default) { web() })
    }
    LaunchedEffect(lens, active) { if (active) lens.run() }
    val sessions by lens.sessions.collectAsState()
    return remember(sessions) { WotLiveLens.rings(sessions) }
}
