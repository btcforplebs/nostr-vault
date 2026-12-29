package com.nostrvault.ui.screens.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AddCircle
import androidx.compose.material.icons.filled.RemoveCircle
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import com.nostrvault.ui.navigation.DockLayout
import com.nostrvault.ui.navigation.DockLayoutStore
import com.nostrvault.ui.navigation.DockScreen
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.WindowBackground

private val RowHeight = 52.dp

/**
 * Dock settings: drag the dock's screens into any order, take one out, add one
 * that is out, or open one without adding it. Each change shows in the dock and
 * is saved as it is made. iOS `DockEditSheet`.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DockSettingsScreen(onBack: () -> Unit, onOpen: (DockScreen) -> Unit) {
    val store = DockLayoutStore.get(LocalContext.current)
    val layout = store.layout
    val colors = LocalNostrVaultColors.current
    var dragging by remember { mutableStateOf<DockScreen?>(null) }
    var dragOffset by remember { mutableFloatStateOf(0f) }
    val rowPx = with(LocalDensity.current) { RowHeight.toPx() }

    // The store, not [layout]: a fast drag swaps twice between two compositions.
    fun move(screen: DockScreen, by: Int): Boolean {
        val next = store.layout.moving(screen, by)
        if (next == store.layout) return false
        store.set(next)
        return true
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Dock settings") },
                navigationIcon = {
                    IconButton(onClick = onBack) { Icon(NostrVaultIcons.Back, contentDescription = "Back") }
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
            Modifier
                .fillMaxSize()
                .padding(padding)
                .verticalScroll(rememberScrollState(), enabled = dragging == null)
                .padding(16.dp),
        ) {
            SectionLabel("In your dock")
            DockCard {
                for (screen in layout.shown) key(screen) {
                    val canRemove = DockLayout.canRemove(screen)
                    val isDragged = dragging == screen
                    DockRow(
                        screen,
                        Modifier
                            .zIndex(if (isDragged) 1f else 0f)
                            .graphicsLayer {
                                translationY = if (isDragged) dragOffset else 0f
                                shadowElevation = if (isDragged) 8.dp.toPx() else 0f
                            }
                            .background(SecondaryGroupedBg)
                            .semantics {
                                customActions = listOf(
                                    CustomAccessibilityAction("Move left in the dock") { move(screen, -1) },
                                    CustomAccessibilityAction("Move right in the dock") { move(screen, 1) },
                                )
                            },
                        lead = {
                            IconButton(onClick = { store.set(store.layout.removing(screen)) }, enabled = canRemove) {
                                Icon(
                                    if (canRemove) Icons.Filled.RemoveCircle else NostrVaultIcons.Lock,
                                    contentDescription = if (canRemove) "Take ${screen.label} out of the dock" else null,
                                    tint = if (canRemove) ErrorRed else SecondaryText,
                                    modifier = Modifier.size(20.dp),
                                )
                            }
                        },
                    ) {
                        if (!canRemove) Text("Always here", color = SecondaryText, fontSize = 13.sp)
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .size(48.dp, RowHeight)
                                .semantics { contentDescription = "Reorder ${screen.label}" }
                                .pointerInput(screen) {
                                    val end = { dragging = null; dragOffset = 0f }
                                    detectDragGestures(
                                        onDragStart = { dragging = screen; dragOffset = 0f },
                                        onDrag = { change, amount ->
                                            change.consume()
                                            dragOffset += amount.y
                                            // Swap with the neighbour once past half its height.
                                            while (dragOffset > rowPx / 2 && move(screen, 1)) dragOffset -= rowPx
                                            while (dragOffset < -rowPx / 2 && move(screen, -1)) dragOffset += rowPx
                                        },
                                        onDragEnd = end,
                                        onDragCancel = end,
                                    )
                                },
                        ) {
                            Icon(NostrVaultIcons.DragHandle, contentDescription = null, tint = SecondaryText, modifier = Modifier.size(20.dp))
                        }
                    }
                }
            }
            Caption(dockCaption(layout))

            Box(Modifier.height(24.dp))
            SectionLabel("Not in your dock")
            DockCard {
                for (screen in layout.hidden) key(screen) {
                    DockRow(
                        screen,
                        lead = {
                            IconButton(onClick = { store.set(store.layout.adding(screen)) }, enabled = !layout.isFull) {
                                Icon(
                                    Icons.Filled.AddCircle,
                                    contentDescription = "Add ${screen.label} to the dock",
                                    tint = if (layout.isFull) SecondaryText else SettingsTile.Green,
                                    modifier = Modifier.size(20.dp),
                                )
                            }
                        },
                    ) {
                        TextButton(onClick = { onOpen(screen) }, modifier = Modifier.semantics { contentDescription = "Open ${screen.label}" }) {
                            Text("Open", color = colors.primaryText, fontSize = 15.sp)
                        }
                    }
                }
            }
            if (layout.isFull) Caption("The dock holds ${DockLayout.MAX_SCREENS}. Take one out to add another.")

            val isStandard = layout == DockLayout.STANDARD
            Box(
                Modifier
                    .padding(vertical = 24.dp)
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(10.dp))
                    .background(SecondaryGroupedBg)
                    .clickable(enabled = !isStandard) { store.reset() }
                    .padding(16.dp),
            ) {
                Text("Reset dock", color = if (isStandard) SecondaryText else colors.primaryText, fontSize = 16.sp)
            }
        }
    }
}

/** What can't be changed and why; with Profile out, where Settings went. */
internal fun dockCaption(layout: DockLayout): String = "Drag to reorder. Vault stays, so you can always get to Settings." +
    if (layout.needsSettingsInVault) " With Profile out, App settings is in the menu at the top of Vault." else ""

@Composable
private fun DockCard(content: @Composable ColumnScope.() -> Unit) {
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(SecondaryGroupedBg), content = content)
}

@Composable
private fun DockRow(
    screen: DockScreen,
    modifier: Modifier = Modifier,
    lead: @Composable () -> Unit,
    trail: @Composable RowScope.() -> Unit,
) {
    Row(verticalAlignment = Alignment.CenterVertically, modifier = modifier.fillMaxWidth().height(RowHeight)) {
        lead()
        Icon(screen.icon, contentDescription = null, tint = LocalNostrVaultColors.current.primary, modifier = Modifier.size(22.dp))
        Text(screen.label, color = PrimaryText, fontSize = 16.sp, modifier = Modifier.weight(1f).padding(start = 12.dp))
        trail()
    }
}
