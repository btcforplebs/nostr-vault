package com.nostrvault.ui.screens.dm

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.sp
import com.nostrvault.service.DMService
import com.nostrvault.service.holdsMedia
import com.nostrvault.service.holdsMediaNow
import dagger.hilt.EntryPoint
import dagger.hilt.InstallIn
import dagger.hilt.android.EntryPointAccessors
import dagger.hilt.components.SingletonComponent

/*
 * Pictures and videos in a message request. Until the conversation is out of
 * Requests each shows a box of the picture's own size that says "Tap to load",
 * and nothing of it is fetched, not even its type or first frame. Web: TapImage.
 */

@EntryPoint
@InstallIn(SingletonComponent::class)
interface DMHeldMediaEntryPoint {
    fun dmService(): DMService
}

/** Whether [conversation] is still a request; held until that is known. */
@Composable
internal fun rememberHoldsMedia(conversation: String): Boolean {
    val context = LocalContext.current
    val dms = remember(context) {
        EntryPointAccessors.fromApplication(context.applicationContext, DMHeldMediaEntryPoint::class.java).dmService()
    }
    val holds = remember(dms, conversation) { dms.holdsMedia(conversation) }
        .collectAsState(initial = remember(dms, conversation) { dms.holdsMediaNow(conversation) })
    return holds.value
}

/** Which of a message's pictures and videos still wait for a tap. */
internal class HeldMedia(private val media: List<String>, private val holding: Boolean, private val tapped: Set<Int>, private val onShow: (Int) -> Unit) {
    fun waits(url: String): Boolean = holding && media.indexOf(url) !in tapped
    fun show(url: String) = onShow(media.indexOf(url))
    val shown: List<String> get() = media.filterNot(::waits)
}

/** Keeps what was tapped while the row scrolls away and back: by place in the message, so no link or its key is saved. */
@Composable
internal fun rememberHeldMedia(media: List<String>, holding: Boolean): HeldMedia {
    var tapped by rememberSaveable { mutableStateOf(emptyList<Int>()) }
    return remember(media, holding, tapped) { HeldMedia(media, holding, tapped.toSet()) { tapped = tapped + it } }
}

/** What stands in for a [kind] ("Photo", "Video") until it is tapped, at the size it will have. */
@Composable
internal fun HeldMediaBox(kind: String, size: Dp, onTap: () -> Unit) {
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .size(size)
            .background(Color.Black.copy(alpha = 0.85f))
            .clickable(onClickLabel = "Load", onClick = onTap)
            .semantics { contentDescription = kind },
    ) {
        Text("Tap to load", color = Color.White, fontSize = 13.sp)
    }
}
