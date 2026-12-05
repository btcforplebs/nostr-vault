package com.nostrvault.ui.screens

import androidx.compose.animation.*
import androidx.compose.ui.draw.alpha
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.*

// ── Wizard colors (from iOS WizardColors) ────────────────────────

internal val WizardBgPrimary = Color(0xFF09090B)
internal val WizardBgCard = Color(0xFF18181B)
internal val WizardBgElevated = Color(0xFF27272A)
internal val WizardBorderSubtle = Color.White.copy(alpha = 0.06f)
// The brand orange ramp (Color.kt AppTheme), not a wizard-only amber.
internal val WizardBorderActive = Color(0xFFE67326).copy(alpha = 0.4f)
internal val WizardAccent = Color(0xFFE67326)
internal val WizardAccentGlow = Color(0xFFE67326).copy(alpha = 0.3f)
internal val WizardTextMuted = Color(0xFF71717A)
internal val WizardGradient = Brush.horizontalGradient(
    colors = listOf(Color(0xFFB35214), Color(0xFFE67326)),
)

// ══════════════════════════════════════════════════════════════════
// Reusable wizard components
// ══════════════════════════════════════════════════════════════════

@Composable
internal fun WizardCard(
    modifier: Modifier = Modifier,
    content: @Composable ColumnScope.() -> Unit,
) {
    Column(
        modifier = modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .background(WizardBgCard)
            .border(1.dp, WizardBorderSubtle, RoundedCornerShape(16.dp))
            .padding(24.dp),
        content = content,
    )
}

@Composable
internal fun WizardOptionCard(
    title: String,
    subtitle: String,
    selected: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = modifier
            .clip(RoundedCornerShape(12.dp))
            .background(if (selected) WizardBgElevated else WizardBgCard)
            .border(
                width = if (selected) 2.dp else 1.dp,
                color = if (selected) WizardBorderActive else WizardBorderSubtle,
                shape = RoundedCornerShape(12.dp),
            )
            .clickable(onClick = onClick)
            .padding(16.dp),
    ) {
        Text(
            text = title,
            color = if (selected) WizardAccent else PrimaryText,
            fontSize = 15.sp,
            fontWeight = FontWeight.SemiBold,
        )
        Spacer(Modifier.height(4.dp))
        Text(
            text = subtitle,
            color = SecondaryText,
            fontSize = 12.sp,
            textAlign = TextAlign.Center,
        )
    }
}

/** How the wizard's main button looks; iOS WizardPrimaryButton. */
internal object WizardButtonLook {
    const val DISABLED_ALPHA = 0.4f

    /** Dimmed while it can't be pressed; a spinner in it stays full. */
    fun alpha(enabled: Boolean, isLoading: Boolean): Float =
        if (enabled || isLoading) 1f else DISABLED_ALPHA
}

@Composable
internal fun WizardPrimaryButton(
    text: String,
    enabled: Boolean = true,
    isLoading: Boolean = false,
    onClick: () -> Unit,
) {
    Button(
        onClick = onClick,
        enabled = enabled && !isLoading,
        shape = RoundedCornerShape(12.dp),
        colors = ButtonDefaults.buttonColors(
            containerColor = Color.Transparent,
            disabledContainerColor = Color.Transparent,
        ),
        contentPadding = PaddingValues(),
        modifier = Modifier
            .fillMaxWidth()
            .height(52.dp),
    ) {
        Box(
            contentAlignment = Alignment.Center,
            // Disabled reads disabled: the whole button at 40%, as on iOS
            // (WizardPrimaryButton.swift). A white label on grey looked tappable (NU7).
            modifier = Modifier
                .fillMaxSize()
                .alpha(WizardButtonLook.alpha(enabled, isLoading))
                .background(brush = WizardGradient, shape = RoundedCornerShape(12.dp)),
        ) {
            if (isLoading) {
                CircularProgressIndicator(
                    color = OnAccent,
                    strokeWidth = 2.dp,
                    modifier = Modifier.size(22.dp),
                )
            } else {
                Text(
                    text = text,
                    color = OnAccent,
                    fontSize = 16.sp,
                    fontWeight = FontWeight.SemiBold,
                )
            }
        }
    }
}

@Composable
internal fun WizardSecondaryButton(
    text: String,
    onClick: () -> Unit,
) {
    TextButton(
        onClick = onClick,
        modifier = Modifier.fillMaxWidth(),
    ) {
        Text(
            text = text,
            color = SecondaryText,
            fontSize = 15.sp,
        )
    }
}

@Composable
internal fun WizardTabRow(
    tabs: List<String>,
    selectedTab: Int,
    onTabSelected: (Int) -> Unit,
) {
    Row(
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        modifier = Modifier.fillMaxWidth(),
    ) {
        for ((index, tab) in tabs.withIndex()) {
            val isSelected = index == selectedTab
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .weight(1f)
                    .clip(RoundedCornerShape(8.dp))
                    .background(if (isSelected) WizardBgElevated else Color.Transparent)
                    .border(
                        width = 1.dp,
                        color = if (isSelected) WizardBorderActive else WizardBorderSubtle,
                        shape = RoundedCornerShape(8.dp),
                    )
                    .clickable { onTabSelected(index) }
                    .padding(vertical = 10.dp),
            ) {
                Text(
                    text = tab,
                    color = if (isSelected) WizardAccent else SecondaryText,
                    fontSize = 14.sp,
                    fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Normal,
                )
            }
        }
    }
}

// ══════════════════════════════════════════════════════════════════
// Step: Profile (New to Nostr)
// ══════════════════════════════════════════════════════════════════

@Composable
internal fun wizardTextFieldColors() = OutlinedTextFieldDefaults.colors(
    focusedBorderColor = WizardAccent,
    unfocusedBorderColor = WizardBorderSubtle,
    cursorColor = WizardAccent,
    focusedLabelColor = WizardAccent,
)
