package com.nostrvault.ui.theme

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.unit.dp

/**
 * Settings › Appearance › Buttons › Solid Buttons (Logen 2026-12-15). Twin of
 * Apple's SolidChrome. On, the app's chrome (top bar pills, the bottom tab
 * bar, floating buttons, the hold and post button menus, the author quick
 * menu) drops the see-through glass for an opaque fill with a crisp edge.
 * Off (the default) leaves the glass as it was.
 *
 * One flag for every glass spot: GlassModifiers (pill, circle, rect, so every
 * GlassPill and DockMenuPanel) and ChromeDropdownMenu read [on]. It is
 * snapshot state, like [AppPalette]: anything drawn from it recomposes when
 * the switch flips. Only [NostrVaultTheme] writes it, from the saved config.
 */
object SolidChrome {
    var on by mutableStateOf(false)

    /** Opaque, a step above the page: white on Light's paper, a lifted grey on black. */
    val fill: Color get() = if (AppPalette.light) Color.White else Color(0xFF2A2A2D)

    /** A crisp edge, so the shape holds on a photo or a page of its own colour. */
    val edge: Color get() =
        if (AppPalette.light) Color(0xFF1C1C1E).copy(alpha = 0.22f) else Color.White.copy(alpha = 0.24f)

    val edgeWidth = 1.dp

    val border: BorderStroke get() = BorderStroke(edgeWidth, edge)
}

/** The solid look behind this: [shape] filled opaque, a crisp edge and a soft lift off the page. */
fun Modifier.solidChromeFill(shape: Shape, shadow: Boolean = true): Modifier = this
    .then(
        if (shadow) {
            Modifier.shadow(
                elevation = 6.dp,
                shape = shape,
                ambientColor = Shade.copy(alpha = 0.28f),
                spotColor = Shade.copy(alpha = 0.28f),
            )
        } else {
            Modifier
        },
    )
    .background(SolidChrome.fill, shape)
    .border(SolidChrome.edgeWidth, SolidChrome.edge, shape)
    .clip(shape)
