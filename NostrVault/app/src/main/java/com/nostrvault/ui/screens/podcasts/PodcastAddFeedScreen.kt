package com.nostrvault.ui.screens.podcasts

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Check
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.podcast.PodcastDiscoveryIndex
import com.nostrvault.data.podcast.PodcastFeed
import com.nostrvault.data.podcast.PodcastFeedLoader
import com.nostrvault.data.podcast.PodcastShowRef
import com.nostrvault.data.podcast.PodcastSubscription
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.launch

/**
 * "Add RSS link": paste a show's feed link, see that it reads as a podcast,
 * then open it or subscribe. Only that one feed is fetched, on the device.
 * Apple twin: PodcastAddFeedView.swift.
 */
@Composable
fun PodcastAddFeedScreen(model: PodcastsViewModel) {
    val scope = rememberCoroutineScope()
    var text by rememberSaveable { mutableStateOf("") }
    var checking by remember { mutableStateOf(false) }
    var found by remember { mutableStateOf<Pair<String, PodcastFeed>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }

    fun check() {
        if (checking) return
        val url = PodcastSubscription.feedUrl(text)
        if (url == null) { error = "That isn't a web link."; return }
        checking = true
        error = null
        scope.launch {
            model.feeds.load(url, force = true)
            checking = false
            when (val state = model.feeds.state(url)) {
                is PodcastFeedLoader.State.Loaded -> found = url to state.feed
                is PodcastFeedLoader.State.Failed -> error = state.message
                else -> error = "That link isn't a podcast feed."
            }
        }
    }

    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text("Paste a show's RSS link. Most podcast hosts and show pages list one.", color = SecondaryText, fontSize = 13.sp)
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedTextField(
                value = text,
                onValueChange = { text = it; found = null; error = null },
                placeholder = { Text("https://example.com/feed.xml") },
                singleLine = true,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, imeAction = ImeAction.Go, autoCorrectEnabled = false),
                keyboardActions = KeyboardActions(onGo = { check() }),
                modifier = Modifier.weight(1f),
            )
            TextButton(onClick = ::check, enabled = !checking && text.isNotBlank()) {
                if (checking) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp) else Text("Check")
            }
        }
        error?.let { Text(it, color = SecondaryText, fontSize = 13.sp) }
        found?.let { (url, feed) -> Preview(url, feed, model) }
    }
}

@Composable
private fun Preview(url: String, feed: PodcastFeed, model: PodcastsViewModel) {
    val store = model.store
    val list by store.list.collectAsState()
    val saving by store.isSaving.collectAsState()
    val item = PodcastSubscription.Feed(url)
    val subscribed = list.contains(item)
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        PodcastShowRow(
            title = feed.title.ifBlank { PodcastFormat.host(url) },
            subtitle = "${feed.playableEpisodes.size} episodes",
            art = feed.imageUrl?.let(PodcastDiscoveryIndex::httpUrl),
        ) { PodcastsTabState.open(PodcastsPage.Show(PodcastShowRef.Feed(url))) }
        Button(onClick = { if (subscribed) store.unsubscribe(item) else store.subscribe(item) }, enabled = store.canEdit && !saving) {
            Icon(if (subscribed) Icons.Filled.Check else Icons.Filled.Add, contentDescription = null, modifier = Modifier.size(18.dp))
            Text(if (subscribed) " Subscribed" else " Subscribe")
        }
    }
}
