package com.nostrvault.ui.components

import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.ui.screens.MentionSuggestions

/**
 * The `@` picker over a chat's message box (DM or group): the feed's chip strip, offering this
 * chat's [members] that match the `@query` at [caret] (MessageMentionQuery). Shows nothing while
 * no `@query` is being typed. [onPick] gets the query being replaced and the person picked.
 */
@Composable
fun ChatMentionStrip(
    text: String,
    caret: Int,
    members: Collection<String>,
    profiles: Map<String, FeedProfile>,
    me: String,
    onPick: (MessageMentionQuery.Active, String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val active = remember(text, caret) { MessageMentionQuery.at(text, caret) } ?: return
    val results = remember(active.query, members, profiles, me) { MessageMentionQuery.candidates(members, profiles, active.query, me) }
    if (results.isEmpty()) return
    MentionSuggestions(results = results, onSelect = { onPick(active, it.pubkey) }, modifier = modifier.padding(horizontal = 12.dp, vertical = 6.dp))
}
