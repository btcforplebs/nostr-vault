package com.nostrvault.ui.screens.podcasts.publish

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.podcast.PodcastEventBuilder
import com.nostrvault.data.podcast.ShowPublishFlow
import com.nostrvault.data.podcast.ShowSigner
import com.nostrvault.service.podcast.PodcastPublisher
import com.nostrvault.ui.screens.audio.publish.PublishCoverPicker
import com.nostrvault.ui.screens.music.MusicBackButton
import com.nostrvault.ui.screens.podcasts.PodcastsPage
import com.nostrvault.ui.screens.podcasts.PodcastsTabState
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.launch

/**
 * New show, or edit one of yours (F4 P2-D). New: details and who signs it. "Publish as me" (default): the owner's
 * signer sends the 10154 only. "Separate show key": a new show key → keep a copy of it ([ShowKeyCopyStep], Tron M2)
 * → publish the show's 10154/0/10002/10063. Either way the show is added to your 10064/10164. Edit keeps the show's
 * `podcast:guid`. Details are kept as a draft per show until the show is out. Apple twin `PodcastShowEditorView`.
 */
@Composable
fun PodcastShowEditorPage(editing: String?, model: PodcastPublishViewModel, onBack: () -> Unit) {
    val scope = rememberCoroutineScope()
    val owner = model.owner
    var title by rememberSaveable { mutableStateOf("") }
    var about by rememberSaveable { mutableStateOf("") }
    var cover by rememberSaveable { mutableStateOf("") }
    var website by rememberSaveable { mutableStateOf("") }
    var category by rememberSaveable { mutableStateOf("") }
    var showKey by rememberSaveable { mutableStateOf<String?>(null) }
    var guid by rememberSaveable { mutableStateOf<String?>(null) }
    var step by remember { mutableStateOf(ShowPublishFlow.Step.DETAILS) }
    var error by remember { mutableStateOf<String?>(null) }
    var signer by remember { mutableStateOf(ShowPublishFlow.Signer.AS_ME) }
    var slot by remember { mutableStateOf<ShowPublishFlow.AsMeSlot?>(null) }

    fun apply(s: PodcastEventBuilder.Show) {
        title = s.title; about = s.description; cover = s.image.orEmpty()
        website = s.websites.firstOrNull().orEmpty(); category = s.categories.firstOrNull().orEmpty(); guid = s.guid
    }

    LaunchedEffect(editing) {
        if (editing != null && showKey == null) {
            showKey = editing
            val saved = model.drafts.draft(editing, owner)
            val s = model.loader.show(editing)
            if (saved != null) apply(saved) else if (s != null) {
                title = s.title.orEmpty(); about = s.summary.orEmpty(); cover = s.imageUrl.orEmpty()
                website = s.website.orEmpty(); guid = s.guid
            }
        }
        // New show: is the "as me" slot free? The default follows the answer.
        if (editing == null && slot == null) {
            val found = runCatching { model.publisher.asMeSlot(owner) }.getOrDefault(ShowPublishFlow.AsMeSlot.UNKNOWN)
            slot = found
            signer = ShowPublishFlow.defaultSigner(found)
        }
    }

    fun draft() = PodcastEventBuilder.Show(
        title = title.trim(), description = about, image = cover.ifEmpty { null },
        websites = if (website.isEmpty()) emptyList() else listOf(website), owner = owner,
        guid = ShowPublishFlow.guid(guid), categories = if (category.isEmpty()) emptyList() else listOf(category),
    )

    fun publish() {
        val key = showKey ?: return
        step = ShowPublishFlow.Step.PUBLISHING
        val d = draft()
        scope.launch {
            try {
                model.publisher.publishShow(d, key, model.servers, isNew = editing == null)
                model.drafts.clear(key, owner)
                model.loader.load(key, force = true)
                model.refreshOwnShows()
                step = ShowPublishFlow.Step.DONE
            } catch (e: Exception) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                error = publishMessage(e)
                if (e is PodcastPublisher.PublishError.AsMeTaken) {
                    // Another device made one meanwhile: switch over.
                    showKey = null
                    slot = ShowPublishFlow.AsMeSlot.TAKEN
                    signer = ShowPublishFlow.Signer.OWN_KEY
                }
                step = ShowPublishFlow.Step.DETAILS
            }
        }
    }

    fun save() {
        error = null
        // The choice changed after a failed try: drop the other signer's key.
        val held = showKey
        if (editing == null && held != null && ShowPublishFlow.isAsMe(held, owner) != (signer == ShowPublishFlow.Signer.AS_ME)) showKey = null
        if (showKey == null && signer == ShowPublishFlow.Signer.AS_ME) {
            if (slot != ShowPublishFlow.AsMeSlot.FREE || owner.isEmpty()) return
            showKey = owner
        }
        if (showKey == null) {
            showKey = model.signer.create(owner) ?: run {
                error = "Couldn't make a key for the show. Nothing was saved."
                return
            }
        }
        val key = showKey ?: return
        val d = draft()
        guid = d.guid
        model.drafts.save(d, key, owner)
        val asMe = ShowPublishFlow.isAsMe(key, owner)
        step = ShowPublishFlow.afterCreate(asMe || model.signer.state.isSafe(key, owner))
        if (step == ShowPublishFlow.Step.PUBLISHING) publish()
    }

    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        MusicBackButton(onBack = onBack)
        Text(if (editing == null) "New show" else "Edit show", color = PrimaryText, fontSize = 22.sp, fontWeight = FontWeight.Bold)
        when (step) {
            ShowPublishFlow.Step.DETAILS -> Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Field(title, "Show name") { title = it }
                Field(about, "What it's about", single = false) { about = it }
                PublishCoverPicker(cover, { cover = it }, model)
                Field(website, "Website (optional)", uri = true) { website = it }
                Field(category, "Category, e.g. music (optional)") { category = it }
                if (editing == null) ShowSignerPicker(signer, slot) { signer = it }
                val problem = ShowPublishFlow.showProblem(title, cover, website)
                Button(onClick = ::save, enabled = problem == null && (editing != null || slot != null)) {
                    Text(if (editing == null) "Create show" else "Save changes")
                }
                if (problem != null && title.isNotEmpty()) Text(problem, color = SecondaryText, fontSize = 12.sp)
            }
            ShowPublishFlow.Step.KEEP_COPY -> showKey?.let { ShowKeyCopyStep(it, title, model) { publish() } }
            ShowPublishFlow.Step.PUBLISHING -> Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                Text("Publishing your show…", color = PrimaryText)
            }
            ShowPublishFlow.Step.DONE -> {
                Text("✓ Your show is out.", color = PrimaryText, fontSize = 15.sp)
                Button(onClick = {
                    val key = showKey ?: return@Button
                    PodcastsTabState.back()
                    PodcastsTabState.open(PodcastsPage.NewEpisode(key))
                }) { Text("Add the first episode") }
            }
        }
        error?.let { Text("⚠ $it", color = SecondaryText, fontSize = 13.sp) }
    }
}

@Composable
internal fun Field(value: String, label: String, single: Boolean = true, uri: Boolean = false, onChange: (String) -> Unit) {
    OutlinedTextField(
        value = value, onValueChange = onChange, label = { Text(label) }, singleLine = single,
        minLines = if (single) 1 else 3, maxLines = if (single) 1 else 8, modifier = Modifier.fillMaxWidth(),
        keyboardOptions = if (uri) KeyboardOptions(keyboardType = KeyboardType.Uri, autoCorrectEnabled = false) else KeyboardOptions.Default,
    )
}

/** What a failed publish tells the person. Apple twin `PodcastShowEditorView.message`. */
fun publishMessage(e: Throwable): String = when (e) {
    is PodcastPublisher.PublishError.ListUnread -> "Couldn't read your list of shows from your relays, so nothing was sent. Try again."
    is PodcastPublisher.PublishError.AsMeTaken -> "Your account already is a show, so nothing was sent. Give this one its own key."
    is PodcastPublisher.PublishError.NotOnRelays -> "None of your relays took it, so it isn't out yet. Your details are kept; try again."
    is PodcastPublisher.PublishError.AccountChanged -> "The account changed. Nothing was sent."
    is PodcastPublisher.PublishError.Show -> when (val c = e.cause0) {
        is ShowSigner.SignError.AccountChanged -> "The account changed. Nothing was sent."
        is ShowSigner.SignError.NoKey -> "This show's key isn't on this phone for this account."
        is ShowSigner.SignError.Refused -> "Not sent: ${c.message}."
        else -> "Couldn't publish. Try again."
    }
    else -> "Couldn't publish. Try again."
}
