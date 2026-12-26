package com.nostrvault.ui.navigation

import androidx.compose.animation.*
import androidx.compose.ui.graphics.TransformOrigin
import androidx.navigation.NavGraphBuilder
import androidx.navigation.NavHostController
import androidx.navigation.NavType
import androidx.navigation.compose.composable
import androidx.navigation.navArgument
import com.nostrvault.service.FeedService
import com.nostrvault.ui.components.ThreadZoomOrigin
import com.nostrvault.ui.screens.ArticleReaderScreen
import com.nostrvault.ui.screens.*
import com.nostrvault.ui.screens.dm.DMThreadScreen
import com.nostrvault.ui.screens.dm.NewMessageScreen
import com.nostrvault.ui.theme.ShellMotion

/** Notes, articles, DMs and the composer, lifted from [NostrVaultNavHost]. */
internal fun NavGraphBuilder.detailRoutes(
    navController: NavHostController,
    feedService: FeedService,
) {
    // ── Detail screens ────────────────────────────────────
    composable(
        route = Screen.AddressLink.route,
        arguments = listOf(navArgument("naddr") { type = NavType.StringType }),
    ) { entry ->
        val naddr = entry.arguments?.getString("naddr") ?: return@composable
        // A group's 39000 tapped in a note: its preview, not the note reader (one-tap Join).
        if (com.nostrvault.data.model.groups.GroupRef.parse(naddr, allowLoopbackWs = false) is com.nostrvault.data.model.groups.GroupRef.Parsed.Ok) {
            androidx.compose.runtime.LaunchedEffect(naddr) {
                navController.navigate(Screen.GroupPreview.createRoute(naddr)) {
                    popUpTo(Screen.AddressLink.route) { inclusive = true }
                }
            }
            return@composable
        }
        com.nostrvault.ui.screens.AddressLinkScreen(
            naddr = naddr,
            feedService = feedService,
            onResolved = { route ->
                navController.navigate(route) {
                    popUpTo(Screen.AddressLink.route) { inclusive = true }
                }
            },
            onBack = { navController.popBackStack() },
        )
    }

    composable(
        route = Screen.ArticleReader.route,
        arguments = listOf(navArgument("noteId") { type = NavType.StringType }),
    ) {
        ArticleReaderScreen(
            onBack = { navController.popBackStack() },
            onProfileClick = { pubkey ->
                navController.navigate(Screen.Profile.createRoute(pubkey))
            },
            onComment = { id ->
                navController.navigate(Screen.ComposeNote.createRoute(replyToNoteId = id))
            },
            onNoteClick = { id ->
                navController.navigate(Screen.NoteDetail.createRoute(id))
            },
            onArticleClick = { id ->
                navController.navigate(Screen.ArticleReader.createRoute(id))
            },
        )
    }

    composable(
        route = Screen.NoteDetail.route,
        arguments = listOf(navArgument("noteId") { type = NavType.StringType }),
        // Zooms open out of the tapped post and closes back into
        // it (iOS #306); from the middle when no post was tapped.
        enterTransition = {
            val origin = ThreadZoomOrigin.take(targetState.id) ?: TransformOrigin.Center
            ShellMotion.growIn(pushMotion(), from = 0.80f, origin = origin)
        },
        // Coming back to a thread is the host's return, not the
        // open-zoom: composable() would otherwise reuse enterTransition.
        popEnterTransition = {
            if (isTabSwitch()) ShellMotion.growIn(tabMotion(), from = ShellMotion.TAB_FROM)
            else ShellMotion.growIn(pushMotion(), from = 1.10f)
        },
        popExitTransition = {
            val origin = ThreadZoomOrigin.closing(initialState.id) ?: TransformOrigin.Center
            ShellMotion.growOut(pushMotion(), to = 0.80f, origin = origin)
        },
    ) { entry ->
        val noteId = entry.arguments?.getString("noteId") ?: return@composable
        NoteDetailScreen(
            noteId = noteId,
            onProfileClick = { pubkey ->
                navController.navigate(Screen.Profile.createRoute(pubkey))
            },
            onNoteClick = { id ->
                navController.navigate(Screen.NoteDetail.createRoute(id))
            },
            onArticleClick = { id ->
                navController.navigate(Screen.ArticleReader.createRoute(id))
            },
            onReply = { id ->
                navController.navigate(Screen.ComposeNote.createRoute(replyToNoteId = id))
            },
            onQuote = { id ->
                navController.navigate(Screen.ComposeNote.createRoute(quoteToNoteId = id))
            },
            onBack = { navController.popBackStack() },
        )
    }

    composable(
        route = Screen.HashtagFeed.route,
        arguments = listOf(navArgument("tag") { type = NavType.StringType }),
    ) {
        HashtagFeedScreen(
            onNoteClick = { id ->
                navController.navigate(Screen.NoteDetail.createRoute(id))
            },
            onArticleClick = { id ->
                navController.navigate(Screen.ArticleReader.createRoute(id))
            },
            onProfileClick = { pubkey ->
                navController.navigate(Screen.Profile.createRoute(pubkey))
            },
            onReply = { id ->
                navController.navigate(Screen.ComposeNote.createRoute(replyToNoteId = id))
            },
            onQuote = { id ->
                navController.navigate(Screen.ComposeNote.createRoute(quoteToNoteId = id))
            },
            onBack = { navController.popBackStack() },
        )
    }

    composable(
        route = Screen.DMThread.route,
        arguments = listOf(
            navArgument("pubkey") { type = NavType.StringType },
            navArgument("draft") { type = NavType.StringType; nullable = true; defaultValue = null },
        ),
    ) { entry ->
        val pubkey = entry.arguments?.getString("pubkey") ?: return@composable
        DMThreadScreen(
            counterpartyPubkey = pubkey,
            initialMessage = entry.arguments?.getString("draft"),
            onProfileClick = { pk ->
                navController.navigate(Screen.Profile.createRoute(pk))
            },
            onBack = { navController.popBackStack() },
        )
    }

    composable(
        route = Screen.NewMessage.route,
        arguments = listOf(
            navArgument("pubkey") { type = NavType.StringType; nullable = true; defaultValue = null },
        ),
    ) {
        NewMessageScreen(
            // The new chat opens in place of the composer (B2), so you see the message you just sent.
            onMessageSent = { pubkey ->
                navController.navigate(Screen.DMThread.createRoute(pubkey)) {
                    popUpTo(Screen.NewMessage.route) { inclusive = true }
                }
            },
            onBack = { navController.popBackStack() },
        )
    }

    composable(
        route = Screen.ComposeNote.route,
        arguments = listOf(
            navArgument("replyTo") { type = NavType.StringType; nullable = true; defaultValue = null },
            navArgument("quoteTo") { type = NavType.StringType; nullable = true; defaultValue = null },
            navArgument("draftId") { type = NavType.StringType; nullable = true; defaultValue = null },
            navArgument("text") { type = NavType.StringType; nullable = true; defaultValue = null },
            navArgument("relays") { type = NavType.StringType; nullable = true; defaultValue = null },
        ),
    ) { entry ->
        ComposeNoteScreen(
            onPublished = { navController.popBackStack() },
            onBack = { navController.popBackStack() },
            onOpenDrafts = { navController.navigate(Screen.Drafts.route) },
            onOpenMediaServers = { navController.navigate(Screen.BlossomSettings.route) },
        )
    }

    composable(
        route = Screen.ModeCompose.route,
        arguments = listOf(
            navArgument("kind") { type = NavType.StringType },
            navArgument("draft") { type = NavType.StringType; nullable = true; defaultValue = null },
        ),
    ) { entry ->
        ModeComposeScreen(onDone = { navController.popBackStack() }, openDraftId = entry.arguments?.getString("draft"))
    }

    composable(Screen.Drafts.route) {
        DraftsScreen(
            onResumeDraft = { draftId, _, replyToId, quoteToId ->
                // An ordinary draft picked in a Relays-feed composer stays on
                // that composer's relays (DraftRelays.effective).
                val relays = navController.previousBackStackEntry
                    ?.takeIf { it.destination.route == Screen.ComposeNote.route }
                    ?.arguments?.getString("relays")
                // Replace the composer this was opened from, rather than
                // stacking a second one behind it (matches iOS, which loads
                // the draft into the open composer). Popping Drafts as well
                // means Back from the resumed draft leaves the composer
                // entirely instead of landing on the list again.
                navController.navigate(
                    Screen.ComposeNote.createRoute(
                        replyToNoteId = replyToId,
                        quoteToNoteId = quoteToId,
                        draftId = draftId,
                        relays = com.nostrvault.ui.screens.ComposeRelaysTarget.parse(relays),
                    )
                ) {
                    popUpTo(Screen.ComposeNote.route) { inclusive = true }
                }
            },
            onBack = { navController.popBackStack() },
        )
    }
}
