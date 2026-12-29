package com.nostrvault.ui.screens.browser

import android.accessibilityservice.AccessibilityServiceInfo
import android.content.Context
import android.os.Build
import android.view.accessibility.AccessibilityManager
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue

/**
 * The one question a page's link put on screen. While it is up nothing takes its place: a script could otherwise
 * swap the site under the reader's thumb between reading and the yes.
 */
internal class BrowserQuestions {
    enum class Kind { LeaveMesh, OpenMesh, MustType, External }

    private var up by mutableStateOf<Pair<Kind, String>?>(null)

    /** The link [kind] asks about, or null when that question isn't up. */
    fun url(kind: Kind): String? = up?.takeIf { it.first == kind }?.second

    /** Puts the question up, unless one is up already. */
    fun ask(kind: Kind, url: String) { if (up == null) up = kind to url }

    /** The reader's yes: the link, once. */
    fun accept(kind: Kind): String? = url(kind)?.also { up = null }

    fun dismiss() { up = null }
}

/**
 * The reader's touches on the page, each good for one question (iOS `BrowserPageView.takeTouch`). WebView says
 * "gesture" for seconds after a touch, so without this one touch would let a script ask again and again.
 */
internal class BrowserTouch(
    /** TalkBack, Switch Access and the like follow a link with no touch. */
    private val assisted: () -> Boolean,
) {
    private var fresh = false

    fun note() { fresh = true }

    fun take(): Boolean = (fresh || assisted()).also { fresh = false }

    companion object {
        fun assisted(context: Context): Boolean {
            val manager = context.getSystemService(AccessibilityManager::class.java) ?: return false
            if (!manager.isEnabled) return false
            if (manager.isTouchExplorationEnabled || Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return true
            return manager.getEnabledAccessibilityServiceList(AccessibilityServiceInfo.FEEDBACK_ALL_MASK).any { it.isAccessibilityTool }
        }
    }
}
