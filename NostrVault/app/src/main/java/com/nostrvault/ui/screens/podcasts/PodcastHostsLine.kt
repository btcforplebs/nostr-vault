package com.nostrvault.ui.screens.podcasts

import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.ui.theme.SecondaryText

/**
 * "Hosted by" on a Nostr show's page (audio hosting plan R0). A host whose own
 * 10064/10164 lists the show is a host; one only the show names reads
 * "claims host" ([com.nostrvault.data.podcast.PodcastHostClaims]), so a show
 * can't borrow someone's name. Web twin: PodcastHosts.jsx.
 */
@Composable
fun PodcastHostsLine(hosts: List<String>, claimed: List<String>, model: PodcastsViewModel) {
    if (hosts.isEmpty() && claimed.isEmpty()) return
    val profiles by model.profiles.collectAsState()
    LaunchedEffect(hosts, claimed) { model.loadProfiles(hosts + claimed) }
    Text(hostsLine(hosts, claimed, profiles), color = SecondaryText, fontSize = 13.sp, maxLines = 3)
}

/** Verified hosts first, then claims, each claim marked. */
internal fun hostsLine(hosts: List<String>, claimed: List<String>, profiles: Map<String, FeedProfile>) = buildAnnotatedString {
    fun name(pk: String) = profiles[pk]?.bestName?.takeIf { it.isNotBlank() } ?: (pk.take(8) + "…")
    append("Hosted by ")
    (hosts.map { it to false } + claimed.map { it to true }).forEachIndexed { i, (pk, isClaim) ->
        if (i > 0) append(", ")
        append(name(pk))
        if (isClaim) withStyle(SpanStyle(fontStyle = FontStyle.Italic)) { append(" (claims host)") }
    }
}
