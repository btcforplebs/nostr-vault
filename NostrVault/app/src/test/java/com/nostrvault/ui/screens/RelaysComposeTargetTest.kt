package com.nostrvault.ui.screens

import com.nostrvault.service.RelayAnswer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** A Relays-feed post goes only to its picked relays (plan §2e). */
class RelaysComposeTargetTest {
    @Test fun theRouteArgumentIsReadAsRelays() {
        assertNull(ComposeRelaysTarget.parse(null))
        // Named, but nothing usable: an empty list, which is refused, not an ordinary post.
        assertEquals(emptyList<String>(), ComposeRelaysTarget.parse(","))
        assertEquals(emptyList<String>(), ComposeRelaysTarget.parse("http://nope"))
        assertEquals(
            listOf("wss://a.example", "wss://b.example"),
            ComposeRelaysTarget.parse("a.example,wss://b.example/,a.example,http://nope"),
        )
        assertEquals(10, ComposeRelaysTarget.parse((1..14).joinToString(",") { "r$it.example" })!!.size)
    }

    @Test fun theComposerSaysWhereItGoes() {
        assertEquals("Posting only to a.example, b.example", ComposeRelaysTarget.line(listOf("wss://a.example", "wss://b.example/x")))
        assertEquals("No relays picked: this post can't be sent", ComposeRelaysTarget.line(emptyList()))
    }

    @Test fun oneOkIsSentAndNoneKeepsEachReason() {
        assertNull(ComposeRelaysTarget.failure(listOf(RelayAnswer("wss://a.example", false, "x"), RelayAnswer("wss://b.example", true, ""))))
        assertEquals(
            "None of the picked relays took it. a.example: blocked: paid relay; b.example: no reason given",
            ComposeRelaysTarget.failure(listOf(RelayAnswer("wss://a.example", false, "blocked: paid relay"), RelayAnswer("wss://b.example", false, ""))),
        )
    }

    private fun src(path: String) = File("src/main/java/com/nostrvault/$path").readText()

    /** The strict path never reaches the ordinary fan-out (local relay, vault, Blastr, inboxes). */
    @Test fun theStrictSendNeverUsesThePostPath() {
        val target = src("ui/screens/compose/ComposeRelaysTarget.kt")
        val publish = src("service/nostr/NostrServiceStrictPublish.kt")
        for (text in listOf(target, publish)) {
            for (wide in listOf("postEvent(", "broadcastConfirmed(", "publishFireAndForget(", "sendToInboxes", "PublishTargets", "Blastr(")) {
                assertFalse("strict send calls $wide", text.contains(wide))
            }
        }
        assertTrue(target.contains("publishOnlyTo("))
        assertTrue(publish.contains("lookupPool.publish("))
    }

    /** In the composer, a target skips the optimistic insert and returns before postEvent. */
    @Test fun theComposerBranchesBeforePostEvent() {
        val vm = src("ui/screens/compose/ComposeNoteViewModel.kt")
        assertTrue(vm.contains("if (chosenRelays() == null) feedService.emitOptimisticNote(postedNote)"))
        val branch = vm.indexOf("ComposeRelaysTarget.send(")
        val ret = vm.indexOf("return@startPost", branch)
        val post = vm.indexOf("nostrService.postEvent(evt", branch)
        assertTrue(branch in 0 until ret && ret < post)
        assertTrue(vm.contains("onlyTo != null && queuedMedia.any { it.url == null }"))
    }

    /** The line above the editor shows what the post will use, an opened draft's relays included. */
    @Test fun theScreenShowsTheComposersOwnAnswer() {
        val screen = src("ui/screens/compose/ComposeNoteScreen.kt")
        assertTrue(screen.contains("val targetRelays by viewModel.targetRelays.collectAsState()"))
        assertTrue(screen.contains("targetRelays?.let { ComposeRelaysLine(it"))
    }

    /** None picked stays in the route; a draft picked in a Relays-feed composer gets that composer's relays. */
    @Test fun theRoutesNeverDropTheRelays() {
        assertTrue(src("ui/navigation/Screen.kt").contains("""it.joinToString(",").ifEmpty { "," }"""))
        assertTrue(src("ui/navigation/DetailRoutes.kt").contains("relays = com.nostrvault.ui.screens.ComposeRelaysTarget.parse(relays)"))
    }
}
