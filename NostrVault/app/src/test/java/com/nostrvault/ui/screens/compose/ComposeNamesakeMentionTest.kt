package com.nostrvault.ui.screens

import androidx.lifecycle.SavedStateHandle
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.NostrService
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test

/** Picking two people with one display name tags both, not the last one twice (AN1 bug 5). */
@OptIn(ExperimentalCoroutinesApi::class)
class ComposeNamesakeMentionTest {
    private val one = "a".repeat(64)
    private val two = "b".repeat(64)
    private val people = listOf(one, two).associateWith { FeedProfile(pubkey = it, displayName = "Alex") }

    @Before fun setUp() = Dispatchers.setMain(StandardTestDispatcher())
    @After fun tearDown() = Dispatchers.resetMain()

    private fun composer() = ComposeNoteViewModel(
        nostrService = mockk<NostrService>(relaxed = true) {
            every { profiles } returns MutableStateFlow(people)
            every { hexToNpub(any()) } answers { "npub1" + firstArg<String>().take(4) }
        },
        feedService = mockk(relaxed = true),
        pendingPostManager = mockk(relaxed = true),
        draftService = mockk(relaxed = true),
        blossomService = mockk(relaxed = true),
        configStore = mockk(relaxed = true) { every { config } returns MutableStateFlow(HavenConfig()) },
        mediaPostQueue = mockk(relaxed = true),
        notificationManager = mockk(relaxed = true),
        blossomPickerMedia = mockk(relaxed = true),
        emojiPalette = mockk(relaxed = true),
        emojiList = mockk(relaxed = true),
        context = mockk(relaxed = true),
        savedStateHandle = SavedStateHandle(),
    )

    @Test fun `each namesake picked is the one tagged`() {
        val vm = composer()
        vm.insertMention(people.getValue(one))
        vm.insertMention(people.getValue(two))
        assertEquals("nostr:npub1aaaa nostr:npub1bbbb", vm.convertMentionsToNostr(vm.content.value).trim())
    }

    @Test fun `reopening a draft with both keeps both`() {
        val draft = "hi @Alex and @Alex·bbbbbbbb"
        val vm = composer()
        val a = vm.mentionToken("Alex", one).also { vm.mentionMap[it] = one }
        val b = vm.mentionToken("Alex", two).also { vm.mentionMap[it] = two }
        assertEquals(draft, "hi $a and $b")
        assertEquals("hi nostr:npub1aaaa and nostr:npub1bbbb", vm.convertMentionsToNostr(draft))
    }
}
