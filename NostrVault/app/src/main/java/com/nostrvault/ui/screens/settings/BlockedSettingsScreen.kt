package com.nostrvault.ui.screens.settings

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.BlockedPeople
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.NostrService
import com.nostrvault.ui.components.AvatarImage
import com.nostrvault.ui.notification.NotificationManager
import com.nostrvault.ui.theme.*
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.StateFlow
import com.nostrvault.service.blockPrivately
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import javax.inject.Inject

/**
 * Blocked accounts settings.
 * Port of iOS BlockedSettingsView: block by npub (published as a NIP-51 kind-10000
 * mute list) and unblock.
 */
@HiltViewModel
class BlockedSettingsViewModel @Inject constructor(
    private val configStore: ConfigStore,
    private val nostrService: NostrService,
    private val notificationManager: NotificationManager,
) : ViewModel() {
    val config: StateFlow<HavenConfig> = configStore.config
    val profiles: StateFlow<Map<String, FeedProfile>> = nostrService.profiles

    fun hexFor(npub: String): String = nostrService.npubToHex(npub) ?: ""

    /** Fetch metadata for the given npubs so names/avatars render. */
    fun ensureProfiles(npubs: List<String>) {
        val hexes = npubs.mapNotNull { nostrService.npubToHex(it) }
        if (hexes.isNotEmpty()) nostrService.fetchMissingProfiles(hexes)
    }

    fun block(npub: String) {
        configStore.blockProfile(npub)
        publishMuteListChange(add = listOf(npub))
    }

    /**
     * Blocks [npub] privately: in the mute list's encrypted part, and out of
     * its public "p" tags. Nothing is stored here first; the block shows once
     * the published list is read back. iOS: ConfigService.blockPrivately.
     */
    fun blockPrivately(npub: String) {
        // Nothing is kept locally, so leaving the screen mid-publish must not
        // cancel it: the block would silently never land.
        viewModelScope.launch {
            withContext(NonCancellable) {
                nostrService.blockPrivately(configStore, npub, onRefused = { notificationManager.showError(it) })
                    ?.let { notificationManager.showError(it) }
            }
        }
    }

    fun unblock(npub: String) {
        val privateBefore = configStore.config.value.let { it.privateBlockedNpubsPerAccount[it.activeOrOwnerNpub()].orEmpty() }
        configStore.unblockProfile(npub)
        publishMuteListChange(remove = listOf(npub), privateBefore = privateBefore)
    }

    private fun publishMuteListChange(
        add: List<String> = emptyList(),
        remove: List<String> = emptyList(),
        privateBefore: List<String> = emptyList(),
    ) {
        val cfg = configStore.config.value
        // The list being published is the ACTIVE account's, so it is signed as
        // that account — labelling it the owner's overwrote the owner's kind 10000.
        // Leaving the screen mid-publish must not cancel it: the block would never go out.
        viewModelScope.launch {
            withContext(NonCancellable) {
                nostrService.publishMuteListChange(
                    cfg.activeOrOwnerNpub(), add, remove, cfg.blockedForActiveAccount(), privateBefore,
                    onRefused = { notificationManager.showError(it) },
                )?.let { notificationManager.showError(it) }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun BlockedSettingsScreen(
    onBack: () -> Unit,
    viewModel: BlockedSettingsViewModel = hiltViewModel(),
) {
    val config by viewModel.config.collectAsState()
    val colors = LocalNostrVaultColors.current

    val lists = BlockedPeople.sections(config)
    val account = config.activeOrOwnerNpub()

    var input by remember { mutableStateOf("") }
    var privately by remember { mutableStateOf(false) }
    val canBlock = input.trim().startsWith("npub1")

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Blocked") },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(NostrVaultIcons.Back, contentDescription = "Back")
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = WindowBackground,
                    titleContentColor = PrimaryText,
                    navigationIconContentColor = PrimaryText,
                ),
            )
        },
        containerColor = WindowBackground,
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .verticalScroll(rememberScrollState())
                .padding(16.dp),
        ) {
            // ── Block Profile ─────────────────────────────────────
            SectionLabel("Block Someone", SettingsHelp.ACCOUNT_BLOCKED)
            Row(verticalAlignment = Alignment.CenterVertically) {
                OutlinedTextField(
                    value = input,
                    onValueChange = { input = it },
                    placeholder = { Text("npub1...") },
                    singleLine = true,
                    modifier = Modifier.weight(1f),
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None),
                    colors = OutlinedTextFieldDefaults.colors(
                        focusedTextColor = PrimaryText,
                        unfocusedTextColor = PrimaryText,
                        cursorColor = colors.primary,
                        focusedBorderColor = colors.primary,
                    ),
                )
                Spacer(Modifier.width(8.dp))
                Button(
                    onClick = {
                        if (privately) viewModel.blockPrivately(input.trim()) else viewModel.block(input.trim())
                        input = ""
                    },
                    enabled = canBlock,
                    colors = ButtonDefaults.buttonColors(containerColor = colors.primary),
                ) { Text("Block") }
            }
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth().padding(top = 8.dp),
            ) {
                Text("Block privately", color = PrimaryText, fontSize = 15.sp, modifier = Modifier.weight(1f))
                Switch(
                    checked = privately,
                    onCheckedChange = { privately = it },
                    colors = SwitchDefaults.colors(checkedTrackColor = colors.primary),
                )
            }
            Text(
                text = if (privately) {
                    "Enter an npub to block it. Only you will see this block. It is encrypted in your block list " +
                        "and shows once your relays have it."
                } else {
                    "Enter an npub to block it. Anyone can see this block in your block list. " +
                        "Blocked profiles are hidden from your feed."
                },
                color = SecondaryText,
                fontSize = 12.sp,
                modifier = Modifier.padding(top = 6.dp),
            )

            Spacer(Modifier.height(24.dp))

            // ── Public / Private ──────────────────────────────────
            // Closed on every visit and after an account switch, never remembered.
            key(account) {
                BlockedSection(
                    title = "Public",
                    note = "Anyone can see these in your block list.",
                    empty = "No public blocks.",
                    npubs = lists.publicBlocks,
                ) { BlockedPeopleRows(lists.publicBlocks, viewModel) }
                Spacer(Modifier.height(24.dp))
                BlockedSection(
                    title = "Private",
                    note = "Only you can see these. They are encrypted in your block list.",
                    empty = "No private blocks.",
                    npubs = lists.privateBlocks,
                ) { BlockedPeopleRows(lists.privateBlocks, viewModel) }
            }

            Spacer(Modifier.height(32.dp))
        }
    }
}


/**
 * One of the Blocked page's lists (iOS: BlockedSettingsView's Public / Private
 * sections). It starts folded away; [people] is only composed while it is open,
 * so a closed list shows and loads no names or pictures.
 */
@Composable
internal fun BlockedSection(
    title: String,
    note: String,
    empty: String,
    npubs: List<String>,
    people: @Composable () -> Unit,
) {
    if (npubs.isEmpty()) {
        SectionLabel(title)
        EmptyRow(empty)
    } else {
        // Forgotten once the list is empty, so the next block doesn't show in an open list.
        var open by remember { mutableStateOf(false) }
        FoldRow(title, npubs.size, open) { open = !open }
        if (open) people()
    }
    Text(text = note, color = SecondaryText, fontSize = 12.sp, modifier = Modifier.padding(top = 6.dp))
}

/** "Public · 12" and an arrow. TalkBack: "Public, 12 blocked", Open or Closed. */
@Composable
private fun FoldRow(title: String, count: Int, open: Boolean, onToggle: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClickLabel = if (open) "Close" else "Open", role = Role.Button, onClick = onToggle)
            .semantics { stateDescription = if (open) "Open" else "Closed" }
            .heightIn(min = 48.dp),
    ) {
        Text(
            text = "$title · $count",
            color = PrimaryText,
            fontSize = 15.sp,
            fontWeight = FontWeight.SemiBold,
            modifier = Modifier.weight(1f).semantics { contentDescription = "$title, $count blocked" },
        )
        Icon(
            imageVector = if (open) NostrVaultIcons.ChevronUp else NostrVaultIcons.ChevronDown,
            contentDescription = null,
            tint = SecondaryText,
        )
    }
}

@Composable
private fun BlockedPeopleRows(npubs: List<String>, viewModel: BlockedSettingsViewModel) {
    LaunchedEffect(npubs) { viewModel.ensureProfiles(npubs) }
    // Recompose names/avatars as profiles arrive.
    val profiles by viewModel.profiles.collectAsState()
    npubs.forEach { npub ->
        val hex = viewModel.hexFor(npub)
        val profile = profiles[hex]
        AccountRow(
            npub = npub,
            hex = hex,
            displayName = profile?.bestName ?: (npub.take(12) + "..."),
            pictureURL = profile?.pictureURL,
            secondaryLine = npub,
        ) {
            TextButton(onClick = { viewModel.unblock(npub) }) {
                Text("Unblock", color = ErrorRed)
            }
        }
    }
}

@Composable
private fun EmptyRow(text: String) {
    Text(text = text, color = TertiaryText, fontSize = 14.sp, modifier = Modifier.padding(vertical = 4.dp))
}

@Composable
private fun AccountRow(
    npub: String,
    hex: String,
    displayName: String,
    pictureURL: String?,
    secondaryLine: String,
    trailing: @Composable RowScope.() -> Unit,
) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 6.dp),
    ) {
        AvatarImage(url = pictureURL, pubkey = hex, size = 32.dp, displayName = displayName)
        Spacer(Modifier.width(10.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(displayName, color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
            Text(
                secondaryLine,
                color = SecondaryText,
                fontSize = 11.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        trailing()
    }
}
