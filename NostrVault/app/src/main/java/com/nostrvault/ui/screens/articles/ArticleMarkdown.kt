package com.nostrvault.ui.screens

import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.TextStyle
import com.nostrvault.data.model.BareNostrRefs
import dev.jeziellago.compose.markdowntext.MarkdownText

/**
 * An article's words. A post named without `nostr:` is a short link here too
 * ([BareNostrRefs.markdownLinks]). Links go through the app's own handler: the
 * library's opens a `nostr:` link in whichever app Android picks.
 */
@Composable
internal fun ArticleMarkdown(markdown: String, style: TextStyle, linkColor: Color, modifier: Modifier = Modifier) {
    val uriHandler = LocalUriHandler.current
    MarkdownText(
        markdown = remember(markdown) { BareNostrRefs.markdownLinks(markdown) },
        style = style,
        linkColor = linkColor,
        modifier = modifier,
        onLinkClicked = { link -> runCatching { uriHandler.openUri(link) } },
    )
}
