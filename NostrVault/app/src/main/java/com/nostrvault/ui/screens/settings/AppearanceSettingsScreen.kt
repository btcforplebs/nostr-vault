package com.nostrvault.ui.screens.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import com.nostrvault.ui.components.EmojiPickerSheet
import com.nostrvault.ui.components.PostStyle
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.service.FeedLanguage
import com.nostrvault.service.NoteTranslationPolicy
import com.nostrvault.service.NoteTranslator
import com.nostrvault.service.PendingPostManager
import com.nostrvault.ui.components.deviceLanguageTags
import com.nostrvault.ui.theme.*
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import javax.inject.Inject

/**
 * Appearance settings: text size, reaction emoji, zaps-only, tab bar animation,
 * and the Translate button on posts.
 * The theme-colour picker and OLED toggle were removed — the app has one
 * appearance: OLED black with the orange accent.
 */

@HiltViewModel
class AppearanceViewModel @Inject constructor(
    private val configStore: ConfigStore,
    private val noteTranslator: NoteTranslator,
    private val pendingPostManager: PendingPostManager,
) : ViewModel() {

    /** How long posts wait before going out: 0 (Off), 5 or 10 seconds. */
    val sendDelaySeconds = pendingPostManager.sendDelaySeconds

    fun setSendDelaySeconds(seconds: Int) = pendingPostManager.setSendDelaySeconds(seconds)

    /** The Translate button under notes in another language. */
    val showTranslateButton = configStore.config
        .map { it.showTranslateButton }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), configStore.config.value.showTranslateButton)

    /** The language notes translate into, with an unset choice resolved to the device's. */
    val translateTarget = configStore.config
        .map { resolveTarget(it.translateTargetLanguage) }
        .stateIn(
            viewModelScope,
            SharingStarted.WhileSubscribed(5000),
            resolveTarget(configStore.config.value.translateTargetLanguage),
        )

    /** "Translate to" choices: device languages first, only what the translator can translate into. */
    val translateTargets: List<String> by lazy {
        NoteTranslationPolicy.pickerList(deviceLanguageTags(), noteTranslator.supportedLanguages)
    }

    private fun resolveTarget(saved: String): String =
        NoteTranslationPolicy.target(saved, deviceLanguageTags(), noteTranslator.supportedLanguages)

    fun setShowTranslateButton(on: Boolean) {
        configStore.update { it.copy(showTranslateButton = on) }
    }

    fun setTranslateTarget(code: String) {
        configStore.update { it.copy(translateTargetLanguage = code) }
    }


    private val _textScale = MutableStateFlow(1.0f)
    val textScale = _textScale.asStateFlow()


    private val _defaultEmoji = MutableStateFlow("+")
    val defaultEmoji = _defaultEmoji.asStateFlow()

    private val _zapsOnly = MutableStateFlow(false)
    val zapsOnly = _zapsOnly.asStateFlow()

    private val _disableTabBarAnimation = MutableStateFlow(false)
    val disableTabBarAnimation = _disableTabBarAnimation.asStateFlow()

    private val _threadedLines = MutableStateFlow(FeedLineLimits.DEFAULT_THREADED)
    val threadedLines = _threadedLines.asStateFlow()

    val showNewPostsPill = configStore.config
        .map { it.showNewPostsPill }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), configStore.config.value.showNewPostsPill)

    val appearanceMode = configStore.config
        .map { it.appearanceMode }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), configStore.config.value.appearanceMode)

    val accent = configStore.config
        .map { it.themeColor }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), configStore.config.value.themeColor)

    fun setAccent(setting: String) {
        configStore.update { it.copy(themeColor = setting) }
    }

    fun setAppearanceMode(mode: String) {
        configStore.update { it.copy(appearanceMode = mode) }
    }

    fun setShowNewPostsPill(on: Boolean) {
        configStore.update { it.copy(showNewPostsPill = on) }
    }

    /** Follower counts from Vertex on profiles; off by default (a signed lookup, see the caption). */
    val vertexLookups = configStore.config
        .map { it.vertexLookups }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), configStore.config.value.vertexLookups)

    fun setVertexLookups(on: Boolean) {
        configStore.update { it.copy(vertexLookups = on) }
    }

    val hideNostrVaultBadge = configStore.config
        .map { it.hideNostrVaultBadge }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), configStore.config.value.hideNostrVaultBadge)

    fun setHideNostrVaultBadge(on: Boolean) {
        configStore.update { it.copy(hideNostrVaultBadge = on) }
    }

    val solidButtons = configStore.config
        .map { it.solidButtons }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), configStore.config.value.solidButtons)

    fun setSolidButtons(on: Boolean) {
        configStore.update { it.copy(solidButtons = on) }
    }

    val postStyle = configStore.config
        .map { PostStyle.from(it.postStyle) }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), PostStyle.from(configStore.config.value.postStyle))

    fun setPostStyle(style: PostStyle) {
        configStore.update { it.copy(postStyle = style.key) }
    }

    init {
        val config = configStore.config.value
        _threadedLines.value = config.threadedLineLimit.coerceIn(FeedLineLimits.RANGE)
        _textScale.value = config.textSizeScale
        _defaultEmoji.value = config.defaultReactionEmoji
        _zapsOnly.value = config.zapsOnlyMode
        _disableTabBarAnimation.value = config.disableTabBarAnimation
    }


    fun setTextScale(scale: Float) {
        _textScale.value = scale
        viewModelScope.launch {
            configStore.update { it.copy(textSizeScale = scale) }
        }
    }

    fun setDefaultEmoji(picked: String) {
        val emoji = defaultReactionFrom(picked) ?: return
        _defaultEmoji.value = emoji
        viewModelScope.launch {
            configStore.update { it.copy(defaultReactionEmoji = emoji) }
        }
    }

    fun toggleZapsOnly(enabled: Boolean) {
        _zapsOnly.value = enabled
        viewModelScope.launch {
            configStore.update { it.copy(zapsOnlyMode = enabled) }
        }
    }

    fun setThreadedLines(lines: Int) {
        val value = lines.coerceIn(FeedLineLimits.RANGE)
        _threadedLines.value = value
        viewModelScope.launch { configStore.update { it.copy(threadedLineLimit = value) } }
    }

    fun toggleTabBarAnimation(disabled: Boolean) {
        _disableTabBarAnimation.value = disabled
        viewModelScope.launch {
            // The nav host shows the bars again once the setting turns off folding.
            configStore.update { it.copy(disableTabBarAnimation = disabled) }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AppearanceSettingsScreen(
    onBack: () -> Unit,
    viewModel: AppearanceViewModel = hiltViewModel(),
) {
    val textScale by viewModel.textScale.collectAsState()
    val defaultEmoji by viewModel.defaultEmoji.collectAsState()
    val zapsOnly by viewModel.zapsOnly.collectAsState()
    val disableTabBarAnimation by viewModel.disableTabBarAnimation.collectAsState()
    val threadedLines by viewModel.threadedLines.collectAsState()
    val showTranslateButton by viewModel.showTranslateButton.collectAsState()
    val translateTarget by viewModel.translateTarget.collectAsState()
    val showNewPostsPill by viewModel.showNewPostsPill.collectAsState()
    val hideNostrVaultBadge by viewModel.hideNostrVaultBadge.collectAsState()
    val sendDelaySeconds by viewModel.sendDelaySeconds.collectAsState()
    val appearanceMode by viewModel.appearanceMode.collectAsState()
    val accent by viewModel.accent.collectAsState()
    val postStyle by viewModel.postStyle.collectAsState()
    val solidButtons by viewModel.solidButtons.collectAsState()

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Appearance") },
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
            AppearanceModeRow(appearanceMode, viewModel::setAppearanceMode)
            Spacer(Modifier.height(32.dp))
            AccentPresetRow(accent, viewModel::setAccent)
            Spacer(Modifier.height(16.dp))
            IconFollowsAccentRow(accent)
            Spacer(Modifier.height(32.dp))
            SolidButtonsSection(solidButtons, viewModel::setSolidButtons)
            Spacer(Modifier.height(32.dp))
            PostStyleRow(postStyle, viewModel::setPostStyle)
            Spacer(Modifier.height(32.dp))

            // Text size
            SettingHeading("Text Size", SettingsHelp.DISPLAY_TEXT_SIZE)
            Spacer(Modifier.height(8.dp))

            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Text("A", color = SecondaryText, fontSize = 12.sp)
                Slider(
                    value = textScale,
                    onValueChange = viewModel::setTextScale,
                    valueRange = 0.8f..1.6f,
                    steps = 7,
                    colors = SliderDefaults.colors(
                        thumbColor = LocalNostrVaultColors.current.primary,
                        activeTrackColor = LocalNostrVaultColors.current.primary,
                    ),
                    modifier = Modifier
                        .weight(1f)
                        .padding(horizontal = 8.dp),
                )
                Text("A", color = SecondaryText, fontSize = 20.sp)
            }

            Text(
                text = "${(textScale * 100).toInt()}%",
                color = TertiaryText,
                fontSize = 13.sp,
                modifier = Modifier.align(Alignment.CenterHorizontally),
            )

            Spacer(Modifier.height(32.dp))

            // OLED toggle removed — OLED black is the only appearance now.

            // Feed text: lines per post in Threaded View (Compact View is gone)
            SettingHeading("Feed Text")
            Spacer(Modifier.height(8.dp))
            LineCountRow("Threaded View", threadedLines, SettingsHelp.DISPLAY_THREADED_LINES, viewModel::setThreadedLines)

            Spacer(Modifier.height(32.dp))

            // Translation: the on-device "Translate" button under posts.
            TranslationSection(
                enabled = showTranslateButton,
                onEnabledChange = viewModel::setShowTranslateButton,
                target = translateTarget,
                targets = viewModel.translateTargets,
                onTargetChange = viewModel::setTranslateTarget,
            )

            Spacer(Modifier.height(32.dp))

            // New Posts pill (iOS Appearance > Feed > "New Posts Pill").
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth(),
            ) {
                SettingHeading("New Posts Pill", SettingsHelp.DISPLAY_NEW_POSTS_PILL, Modifier.weight(1f))
                Switch(
                    checked = showNewPostsPill,
                    onCheckedChange = viewModel::setShowNewPostsPill,
                    colors = SwitchDefaults.colors(
                        checkedThumbColor = OnAccent,
                        checkedTrackColor = LocalNostrVaultColors.current.primary,
                    ),
                )
            }

            Spacer(Modifier.height(32.dp))

            // iOS Appearance > Posts > "Hide Nostr Vault logo on posts". Off: the logo shows.
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth(),
            ) {
                SettingHeading("Hide Nostr Vault logo on posts", modifier = Modifier.weight(1f))
                Switch(
                    checked = hideNostrVaultBadge,
                    onCheckedChange = viewModel::setHideNostrVaultBadge,
                    colors = SwitchDefaults.colors(
                        checkedThumbColor = OnAccent,
                        checkedTrackColor = LocalNostrVaultColors.current.primary,
                    ),
                )
            }

            Spacer(Modifier.height(32.dp))

            // Send delay: the undo window before a post goes out
            SettingHeading("Send Delay", SettingsHelp.POST_SEND_DELAY)
            Spacer(Modifier.height(12.dp))
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                PendingPostManager.SEND_DELAY_CHOICES.forEach { seconds ->
                    val isSelected = sendDelaySeconds == seconds
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .weight(1f)
                            .height(40.dp)
                            .clip(RoundedCornerShape(10.dp))
                            .background(
                                if (isSelected) LocalNostrVaultColors.current.primary.copy(alpha = 0.2f)
                                else TertiaryGroupedBg,
                            )
                            .then(
                                if (isSelected) Modifier.border(
                                    2.dp,
                                    LocalNostrVaultColors.current.primary,
                                    RoundedCornerShape(10.dp),
                                )
                                else Modifier
                            )
                            .clickable { viewModel.setSendDelaySeconds(seconds) },
                    ) {
                        Text(
                            text = if (seconds == 0) "Off" else "${seconds}s",
                            color = PrimaryText,
                            fontSize = 15.sp,
                            fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Normal,
                        )
                    }
                }
            }

            Spacer(Modifier.height(32.dp))

            // Keep the tab bar full size (iOS wording)
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth(),
            ) {
                SettingHeading("Keep Tab Bar Full Size", SettingsHelp.DISPLAY_TAB_BAR_ANIMATION, Modifier.weight(1f))
                Switch(
                    checked = disableTabBarAnimation,
                    onCheckedChange = viewModel::toggleTabBarAnimation,
                    colors = SwitchDefaults.colors(
                        checkedThumbColor = OnAccent,
                        checkedTrackColor = LocalNostrVaultColors.current.primary,
                    ),
                )
            }

            Spacer(Modifier.height(32.dp))

            // Zaps Only mode
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth(),
            ) {
                SettingHeading("Zaps Only", SettingsHelp.DISPLAY_ZAPS_ONLY, Modifier.weight(1f))
                Switch(
                    checked = zapsOnly,
                    onCheckedChange = viewModel::toggleZapsOnly,
                    colors = SwitchDefaults.colors(
                        checkedThumbColor = OnAccent,
                        checkedTrackColor = LocalNostrVaultColors.current.primary,
                    ),
                )
            }

            Spacer(Modifier.height(32.dp))

            // Follower counts from Vertex (moved here from Privacy, Logen 2026-12-02).
            val vertexLookups by viewModel.vertexLookups.collectAsState()
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth(),
            ) {
                SettingHeading("Follower Counts from Vertex", SettingsHelp.PRIVACY_VERTEX, Modifier.weight(1f))
                Switch(
                    checked = vertexLookups,
                    onCheckedChange = viewModel::setVertexLookups,
                    colors = SwitchDefaults.colors(
                        checkedThumbColor = OnAccent,
                        checkedTrackColor = LocalNostrVaultColors.current.primary,
                    ),
                )
            }
            Caption("Off, a profile shows how many people in your web of trust follow them. On, it shows how many follow them across the network; the request is signed by your key, so Vertex learns whose profiles you open.")

            if (!zapsOnly) {
                Spacer(Modifier.height(32.dp))

                // Default reaction emoji
                SettingHeading("Default Reaction", SettingsHelp.DISPLAY_DEFAULT_REACTION)
                Spacer(Modifier.height(12.dp))

                // One row that opens the full picker, as on iPhone
                // (AppearanceSettingsView): any emoji, not eight presets.
                var showEmojiPicker by remember { mutableStateOf(false) }
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(10.dp))
                        .background(TertiaryGroupedBg)
                        .clickable(onClickLabel = "Choose the default reaction") { showEmojiPicker = true }
                        .padding(horizontal = 14.dp, vertical = 10.dp),
                ) {
                    Text("Reaction", color = PrimaryText, modifier = Modifier.weight(1f))
                    Text(defaultEmoji, fontSize = 24.sp)
                    Spacer(Modifier.width(6.dp))
                    Icon(
                        NostrVaultIcons.Navigate,
                        contentDescription = null,
                        tint = SecondaryText,
                        modifier = Modifier.size(16.dp),
                    )
                }
                if (showEmojiPicker) {
                    EmojiPickerSheet(
                        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
                        onDismiss = { showEmojiPicker = false },
                        onSelectEmoji = { emoji ->
                            viewModel.setDefaultEmoji(emoji)
                            showEmojiPicker = false
                        },
                    )
                }
            }
        }
    }
}

/** One feed layout's line count with minus/plus buttons, clamped to [FeedLineLimits.RANGE]. */
@Composable
private fun LineCountRow(title: String, lines: Int, help: SettingsHelp, onChange: (Int) -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.weight(1f)) {
            Text(title, color = PrimaryText, fontSize = 15.sp)
            InfoButton(help)
        }
        LineCountButton("−", "Fewer lines", enabled = lines > FeedLineLimits.RANGE.first) { onChange(lines - 1) }
        Text(
            text = if (lines == 1) "1 line" else "$lines lines",
            color = SecondaryText,
            fontSize = 15.sp,
            textAlign = androidx.compose.ui.text.style.TextAlign.Center,
            modifier = Modifier.width(72.dp),
        )
        LineCountButton("+", "More lines", enabled = lines < FeedLineLimits.RANGE.last) { onChange(lines + 1) }
    }
}

@Composable
private fun LineCountButton(symbol: String, label: String, enabled: Boolean, onClick: () -> Unit) {
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .size(36.dp)
            .clip(CircleShape)
            .background(SecondaryText.copy(alpha = if (enabled) 0.15f else 0.06f))
            .clickable(enabled = enabled, onClickLabel = label, onClick = onClick),
    ) {
        Text(symbol, color = if (enabled) PrimaryText else TertiaryText, fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
    }
}

/**
 * Appearance > Translation: the "Translate" button under posts in another
 * language, and the language they translate into. Translation runs on the
 * phone (Mozilla Bergamot); only the language model is downloaded, once per language.
 */
@Composable
private fun TranslationSection(
    enabled: Boolean,
    onEnabledChange: (Boolean) -> Unit,
    target: String,
    targets: List<String>,
    onTargetChange: (String) -> Unit,
) {
    Text(
        text = "Translation",
        color = PrimaryText,
        fontSize = 16.sp,
        fontWeight = FontWeight.SemiBold,
    )
    Spacer(Modifier.height(8.dp))
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Text(text = "Translate Button on Posts", color = PrimaryText, fontSize = 15.sp)
            Text(
                text = "Posts in another language get a Translate button. Translation happens on your phone; " +
                    "the first time for a language, its model is downloaded from Mozilla.",
                color = SecondaryText,
                fontSize = 13.sp,
            )
        }
        Switch(
            checked = enabled,
            onCheckedChange = onEnabledChange,
            colors = SwitchDefaults.colors(
                checkedThumbColor = OnAccent,
                checkedTrackColor = LocalNostrVaultColors.current.primary,
            ),
        )
    }

    if (enabled) {
        var expanded by remember { mutableStateOf(false) }
        Box {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .fillMaxWidth()
                    .clickable(onClickLabel = "Choose language") { expanded = true }
                    .padding(vertical = 12.dp),
            ) {
                Text("Translate To", color = PrimaryText, fontSize = 15.sp, modifier = Modifier.weight(1f))
                Text(
                    text = FeedLanguage(target).displayName(),
                    color = LocalNostrVaultColors.current.primaryText,
                    fontSize = 15.sp,
                )
            }
            DropdownMenu(
                expanded = expanded,
                onDismissRequest = { expanded = false },
                modifier = Modifier.heightIn(max = 420.dp),
            ) {
                targets.forEach { code ->
                    DropdownMenuItem(
                        text = {
                            Text(
                                text = FeedLanguage(code).displayName(),
                                color = if (code == target) LocalNostrVaultColors.current.primary else PrimaryText,
                                fontWeight = if (code == target) FontWeight.SemiBold else FontWeight.Normal,
                            )
                        },
                        onClick = {
                            onTargetChange(code)
                            expanded = false
                        },
                    )
                }
            }
        }
    }
}

/** A setting's title with its (i), in place of a grey caption under it. */
@Composable
internal fun SettingHeading(title: String, help: SettingsHelp? = null, modifier: Modifier = Modifier) {
    Row(verticalAlignment = Alignment.CenterVertically, modifier = modifier) {
        Text(
            text = title,
            color = PrimaryText,
            fontSize = 16.sp,
            fontWeight = FontWeight.SemiBold,
        )
        if (help != null) InfoButton(help)
    }
}

/** A picked reaction, trimmed; a blank pick changes nothing. */
internal fun defaultReactionFrom(picked: String): String? = picked.trim().ifEmpty { null }
