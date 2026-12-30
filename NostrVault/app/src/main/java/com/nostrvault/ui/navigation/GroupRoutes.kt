package com.nostrvault.ui.navigation

import androidx.compose.runtime.Composable
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.navigation.NavGraphBuilder
import androidx.navigation.NavHostController
import androidx.navigation.NavType
import androidx.navigation.compose.composable
import androidx.navigation.navArgument
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.ui.screens.groups.GroupChatScreen
import com.nostrvault.ui.screens.groups.GroupCreateScreen
import com.nostrvault.ui.screens.groups.GroupEditScreen
import com.nostrvault.ui.screens.groups.GroupInfoScreen
import com.nostrvault.ui.screens.groups.GroupJoinSheet
import com.nostrvault.ui.screens.groups.GroupRelayScreen
import com.nostrvault.ui.screens.groups.GroupVoiceRoomScreen
import com.nostrvault.ui.screens.groups.GroupsViewModel

/**
 * The NIP-29 group screens (groups D3): chat, the group's page, its relay's page, "Join a group", and
 * "Create a group" / "Edit group" (GroupAdmin). A route
 * carries the relay and id as typed into the app; they are parsed again here
 * with the same refusals as everywhere else (GroupRef), never trusted as is.
 */
internal fun NavGraphBuilder.groupRoutes(navController: NavHostController) {
    val refArgs = listOf(
        navArgument("relay") { type = NavType.StringType; nullable = true; defaultValue = null },
        navArgument("id") { type = NavType.StringType; nullable = true; defaultValue = null },
    )

    composable(route = Screen.GroupChat.route, arguments = refArgs) { entry ->
        val ref = groupRef(entry.arguments?.getString("relay"), entry.arguments?.getString("id")) ?: return@composable
        GroupChatScreen(
            ref = ref,
            onInfo = { navController.navigate(Screen.GroupInfo.createRoute(ref)) },
            onVoiceRoom = { navController.navigate(Screen.GroupVoiceRoom.createRoute(ref)) { launchSingleTop = true } },
            onBack = { navController.popBackStack() },
            onProfileClick = { pk -> navController.navigate(Screen.Profile.createRoute(pk)) },
            moves = com.nostrvault.ui.screens.groups.RelayChatsMoves(
                onAllChats = { RelayChatsVisit.open(ref.relayUrl) },
                // In this chat's place, so Back still leaves the chats. It is read by being on screen (GroupChatReading).
                onChat = { next -> navController.navigate(Screen.GroupChat.createRoute(next)) { popUpTo(Screen.GroupChat.route) { inclusive = true } } },
                onFeed = { GroupsFeedVisit.open(ref.relayUrl) },
                onAbout = { navController.navigate(Screen.GroupRelay.createRoute(ref.relayUrl)) },
            ),
        )
    }

    composable(route = Screen.GroupVoiceRoom.route, arguments = refArgs) { entry ->
        val ref = groupRef(entry.arguments?.getString("relay"), entry.arguments?.getString("id")) ?: return@composable
        GroupVoiceRoomScreen(
            ref = ref,
            onBack = { navController.popBackStack() },
            // Pushed over the room, so Back returns to it; the room keeps going.
            onProfileClick = { pk -> navController.navigate(Screen.Profile.createRoute(pk)) },
            // Play music: the Feed tab on Audio (Music), as the bottom bar would show it; the room stays minimized.
            onOpenAudio = {
                com.nostrvault.ui.screens.audio.AudioTabState.select(com.nostrvault.ui.screens.audio.AudioTab.MUSIC)
                FeedTabPicker.request.value = com.nostrvault.data.model.FeedMode.MUSIC
                navController.navigate(Screen.Feed.route) {
                    popUpTo(Screen.Feed.route) { saveState = true }
                    launchSingleTop = true
                    restoreState = true
                }
            },
        )
    }

    composable(route = Screen.GroupInfo.route, arguments = refArgs) { entry ->
        val ref = groupRef(entry.arguments?.getString("relay"), entry.arguments?.getString("id")) ?: return@composable
        GroupPageRoute(navController, ref, initialCode = null)
    }

    composable(route = Screen.GroupRelay.route, arguments = refArgs.take(1)) { entry ->
        val relay = groupRelay(entry.arguments?.getString("relay")) ?: return@composable
        GroupRelayScreen(
            relayUrl = relay,
            onGroup = { ref -> navController.navigate(Screen.GroupInfo.createRoute(ref)) },
            // The Relays feed now shows it: back to the Feed tab.
            onFeedOpened = { navController.popBackStack(Screen.Feed.route, inclusive = false) },
            onBack = { navController.popBackStack() },
        )
    }

    composable(route = Screen.GroupEdit.route, arguments = refArgs) { entry ->
        val ref = groupRef(entry.arguments?.getString("relay"), entry.arguments?.getString("id")) ?: return@composable
        GroupEditScreen(ref = ref, onDone = { navController.popBackStack() })
    }

    composable(route = Screen.GroupCreate.route) {
        GroupCreateScreen(
            // The new group opens in place of this screen.
            onCreated = { ref ->
                navController.navigate(Screen.GroupChat.createRoute(ref)) {
                    popUpTo(Screen.GroupCreate.route) { inclusive = true }
                }
            },
            onCancel = { navController.popBackStack() },
        )
    }

    composable(
        route = Screen.GroupPreview.route,
        arguments = listOf(
            navArgument("ref") { type = NavType.StringType; nullable = true; defaultValue = null },
            navArgument("code") { type = NavType.StringType; nullable = true; defaultValue = null },
        ),
    ) { entry ->
        val text = entry.arguments?.getString("ref").orEmpty()
        val code = entry.arguments?.getString("code")
        val groupsModel: GroupsViewModel = hiltViewModel()
        // Loopback test relays only parse in a debug build that allows them (as Join a group does).
        val ref = GroupRef.parse(text, groupsModel.allowLoopback).refOrNull()
        if (ref == null) {
            // Not a group we can open: Join a group shows why, with the text filled in.
            GroupJoinSheet(
                initial = text, initialCode = code,
                onJoined = { joined -> navController.navigate(Screen.GroupChat.createRoute(joined)) { popUpTo(Screen.GroupPreview.route) { inclusive = true } } },
                onCancel = { navController.popBackStack() },
            )
            return@composable
        }
        GroupPageRoute(navController, ref, code, groupsModel)
    }

    composable(
        route = Screen.GroupJoin.route,
        arguments = listOf(
            navArgument("ref") { type = NavType.StringType; nullable = true; defaultValue = null },
            navArgument("code") { type = NavType.StringType; nullable = true; defaultValue = null },
        ),
    ) { entry ->
        GroupJoinSheet(
            initial = entry.arguments?.getString("ref"),
            initialCode = entry.arguments?.getString("code"),
            // The group just joined opens in place of this screen.
            onJoined = { ref ->
                navController.navigate(Screen.GroupChat.createRoute(ref)) {
                    popUpTo(Screen.GroupJoin.route) { inclusive = true }
                }
            },
            onCancel = { navController.popBackStack() },
        )
    }
}

/**
 * A group's page, from its chat, the Groups list or a link ([GroupInfoScreen]).
 * Open chat goes back to the chat it was opened from, or opens it in the page's place.
 */
@Composable
private fun GroupPageRoute(
    navController: NavHostController,
    ref: GroupRef,
    initialCode: String?,
    viewModel: GroupsViewModel = hiltViewModel(),
) {
    fun chatBehind() = navController.previousBackStackEntry?.let {
        it.destination.route == Screen.GroupChat.route &&
            groupRef(it.arguments?.getString("relay"), it.arguments?.getString("id")) == ref
    } == true
    GroupInfoScreen(
        ref = ref,
        initialCode = initialCode,
        onOpenChat = {
            if (chatBehind()) navController.popBackStack()
            else {
                val page = navController.currentBackStackEntry?.destination?.route
                navController.navigate(Screen.GroupChat.createRoute(ref)) { if (page != null) popUpTo(page) { inclusive = true } }
            }
        },
        // Left: back past the chat too.
        onLeft = {
            val overChat = chatBehind()
            navController.popBackStack()
            if (overChat) navController.popBackStack()
        },
        onBack = { navController.popBackStack() },
        onEdit = { navController.navigate(Screen.GroupEdit.createRoute(ref)) { launchSingleTop = true } },
        onVoiceRoom = { navController.navigate(Screen.GroupVoiceRoom.createRoute(ref)) { launchSingleTop = true } },
        onProfileClick = { pk -> navController.navigate(Screen.Profile.createRoute(pk)) },
        // Opened from its relay's page: back to that one, not a second copy of it.
        onRelay = {
            val behind = navController.previousBackStackEntry
            if (behind?.destination?.route == Screen.GroupRelay.route && groupRelay(behind.arguments?.getString("relay")) == ref.relayUrl) navController.popBackStack()
            else navController.navigate(Screen.GroupRelay.createRoute(ref.relayUrl))
        },
        viewModel = viewModel,
    )
}

/** Loopback test relays only parse in a debug build that allows them; elsewhere the route opens nothing. */
private fun groupRef(relay: String?, id: String?): GroupRef? {
    if (relay == null || id == null) return null
    return GroupRef.make(relay, id, allowLoopbackWs = true).refOrNull()
}

/** A relay's address, with the same refusals as a group on it. */
private fun groupRelay(relay: String?): String? = groupRef(relay, "_")?.relayUrl
