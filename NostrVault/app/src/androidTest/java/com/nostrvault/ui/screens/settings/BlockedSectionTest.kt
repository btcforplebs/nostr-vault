package com.nostrvault.ui.screens.settings

import androidx.compose.material3.Text
import androidx.compose.foundation.layout.Column
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.nostrvault.ui.theme.NostrVaultTheme
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** The Blocked page's lists start folded away (Logen 2026-12-30: no profile pictures until you open one). */
@RunWith(AndroidJUnit4::class)
class BlockedSectionTest {
    @get:Rule val rule = createComposeRule()

    private var npubs by mutableStateOf(listOf("npub1alice", "npub1bob"))
    private var visit by mutableStateOf(true)
    private var rowsDrawn = 0

    private fun show() = rule.setContent {
        NostrVaultTheme {
            if (visit) Column {
                BlockedSection("Public", NOTE, EMPTY, npubs) {
                    SideEffect { rowsDrawn++ }
                    npubs.forEach { Text(it) }
                }
            }
        }
    }

    private fun assertRow(count: Int, state: String) {
        rule.onNodeWithText("Public · $count").assertExists()
        val said = rule.onNodeWithContentDescription("Public, $count blocked").fetchSemanticsNode().config
        assertEquals(state, said.getOrNull(SemanticsProperties.StateDescription))
    }

    @Test
    fun startsClosedWithTheCountAndDrawsNobody() {
        show()
        assertRow(2, "Closed")
        rule.onNodeWithText("npub1alice").assertDoesNotExist()
        rule.onNodeWithText(NOTE).assertExists()
        assertEquals(0, rowsDrawn)
    }

    @Test
    fun aTapOpensAndAnotherCloses() {
        show()
        rule.onNodeWithText("Public · 2").performClick()
        assertRow(2, "Open")
        rule.onNodeWithText("npub1alice").assertExists()
        rule.onNodeWithText("Public · 2").performClick()
        assertRow(2, "Closed")
        rule.onNodeWithText("npub1alice").assertDoesNotExist()
    }

    @Test
    fun blockingSomeoneKeepsItClosedAndRaisesTheCount() {
        show()
        rule.runOnIdle { npubs = npubs + "npub1carol" }
        assertRow(3, "Closed")
        rule.runOnIdle { assertEquals(0, rowsDrawn) }
    }

    @Test
    fun comingBackFindsItClosed() {
        show()
        rule.onNodeWithText("Public · 2").performClick()
        rule.runOnIdle { visit = false }
        rule.runOnIdle { visit = true }
        assertRow(2, "Closed")
    }

    @Test
    fun anEmptyListSaysSoAndTheNextBlockIsClosed() {
        show()
        rule.onNodeWithText("Public · 2").performClick()
        rule.runOnIdle { npubs = emptyList() }
        rule.onNodeWithText(EMPTY).assertExists()
        rule.onNodeWithText(NOTE).assertExists()
        rule.runOnIdle { npubs = listOf("npub1carol") }
        assertRow(1, "Closed")
        rule.onNodeWithText("npub1carol").assertDoesNotExist()
    }

    private companion object {
        const val NOTE = "Anyone can see these in your block list."
        const val EMPTY = "No public blocks."
    }
}
