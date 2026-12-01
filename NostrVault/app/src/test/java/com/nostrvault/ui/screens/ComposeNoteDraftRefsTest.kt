package com.nostrvault.ui.screens

import android.content.Context
import androidx.lifecycle.SavedStateHandle
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.Draft
import com.nostrvault.data.model.FeedNote
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.DraftService
import com.nostrvault.service.FeedService
import com.nostrvault.service.NostrService
import io.mockk.every
import io.mockk.mockk
import io.mockk.verify
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * A draft whose reply parent or quoted note isn't in memory (Tidy, nv-research
 * c6633663): the composer fetches it, shows it once it lands, and until then
 * builds its tags from what the draft saved, so a resumed reply never posts
 * as a new note and a quote keeps its author.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class ComposeNoteDraftRefsTest {
    private val parentAuthor = "b".repeat(64)
    private val quotedAuthor = "c".repeat(64)
    private val parentId = "1".repeat(64)
    private val rootId = "2".repeat(64)
    private val quoteId = "3".repeat(64)

    @Before fun setUp() { Dispatchers.setMain(UnconfinedTestDispatcher()) }
    @After fun tearDown() { Dispatchers.resetMain() }

    private fun note(id: String, pubkey: String, tags: List<List<String>> = emptyList()) = FeedNote.fromEvent(
        id = id, pubkey = pubkey, content = "loaded", tags = tags, createdAt = 1_793_000_000, kind = 1, verify = { true },
    )

    private class Setup(val vm: ComposeNoteViewModel, val feed: FeedService, val cache: MutableStateFlow<Map<String, FeedNote>>)

    private fun setup(draft: Draft?, state: Map<String, String>): Setup {
        val nostr = mockk<NostrService>(relaxed = true)
        every { nostr.profiles } returns MutableStateFlow(emptyMap())
        every { nostr.serverLists } returns MutableStateFlow(emptyMap())
        every { nostr.outboxRelays } returns MutableStateFlow(emptyMap())
        val config = mockk<ConfigStore>(relaxed = true)
        every { config.config } returns MutableStateFlow(HavenConfig())
        every { config.activeAccountHexPubkey } returns MutableStateFlow("f".repeat(64))
        val drafts = mockk<DraftService>(relaxed = true)
        every { drafts.drafts } returns MutableStateFlow(listOfNotNull(draft))
        if (draft != null) every { drafts.findDraft(draft.id) } returns draft
        val cache = MutableStateFlow<Map<String, FeedNote>>(emptyMap())
        val feed = mockk<FeedService>(relaxed = true)
        every { feed.parentNotesCache } returns cache
        // Nothing in memory until the cache has it, as after a restart.
        every { feed.quoteTarget(any()) } answers { cache.value[firstArg()] }
        val vm = ComposeNoteViewModel(
            nostrService = nostr,
            feedService = feed,
            pendingPostManager = mockk(relaxed = true),
            draftService = drafts,
            blossomService = mockk(relaxed = true),
            configStore = config,
            mediaPostQueue = mockk(relaxed = true),
            notificationManager = mockk(relaxed = true),
            blossomPickerMedia = mockk(relaxed = true),
            emojiPalette = mockk<com.nostrvault.data.local.EmojiPaletteStore>(relaxed = true).also {
                every { it.state } returns MutableStateFlow(com.nostrvault.data.local.EmojiPalette.State())
            },
            emojiList = mockk<com.nostrvault.service.EmojiListRepository>(relaxed = true).also {
                every { it.library } returns MutableStateFlow(com.nostrvault.service.EmojiListRepository.Library())
            },
            context = mockk<Context>(relaxed = true),
            savedStateHandle = SavedStateHandle(state),
        )
        return Setup(vm, feed, cache)
    }

    private val replyDraft = Draft(id = "d1", content = "hi", replyToId = parentId, rootId = rootId, replyPubkey = parentAuthor)

    @Test fun resumedReplyWithParentMissingStillPostsAsReply() {
        val s = setup(replyDraft, mapOf("replyTo" to parentId, "draftId" to "d1"))
        val (tags, kind) = s.vm.buildReplyTags()
        assertEquals(1, kind)
        assertTrue(tags.toString(), listOf("e", rootId, "", "root") in tags)
        assertTrue(tags.toString(), listOf("e", parentId, "", "reply", parentAuthor) in tags)
        assertTrue(tags.toString(), listOf("p", parentAuthor) in tags)
    }

    @Test fun replyToRootWithNoAuthorKnownLeavesNoEmptyAuthor() {
        val s = setup(Draft(id = "d2", content = "hi", replyToId = parentId), mapOf("replyTo" to parentId, "draftId" to "d2"))
        val (tags, _) = s.vm.buildReplyTags()
        assertEquals(listOf(listOf("e", parentId, "", "root")), tags)
    }

    @Test fun resumedReplyFetchesParentAndShowsItWhenItLands() {
        val s = setup(replyDraft, mapOf("replyTo" to parentId, "draftId" to "d1"))
        verify { s.feed.fetchMissingNote(parentId) }
        assertNull(s.vm.replyParent.value)
        val parent = note(parentId, parentAuthor, listOf(listOf("e", rootId, "", "root")))
        s.cache.value = mapOf(parentId to parent)
        assertEquals(parent, s.vm.replyParent.value)
        // Loaded: the real note builds the tags.
        assertTrue(listOf("e", parentId, "", "reply", parentAuthor) in s.vm.buildReplyTags().first)
    }

    @Test fun quoteNotLoadedIsFetchedAndShown() {
        val s = setup(null, mapOf("quoteTo" to quoteId))
        verify { s.feed.fetchMissingNote(quoteId) }
        assertNull(s.vm.quotedNote.value)
        val quoted = note(quoteId, quotedAuthor)
        s.cache.value = mapOf(quoteId to quoted)
        assertEquals(quoted, s.vm.quotedNote.value)
    }

    @Test fun draftCarriesQuoteAuthorAndRoot() {
        // Quote loaded: its author goes in the draft.
        val loaded = setup(null, mapOf("quoteTo" to quoteId))
        loaded.cache.value = mapOf(quoteId to note(quoteId, quotedAuthor))
        assertEquals(quotedAuthor, loaded.vm.draftOf("x").quotePubkey)

        // Resumed and not loaded: the saved author and root survive the next save.
        val saved = Draft(id = "d3", content = "x", replyToId = parentId, rootId = rootId, replyPubkey = parentAuthor,
            quoteId = quoteId, quotePubkey = quotedAuthor)
        val s = setup(saved, mapOf("replyTo" to parentId, "quoteTo" to quoteId, "draftId" to "d3"))
        val d = s.vm.draftOf("x")
        assertEquals(listOf(rootId, parentAuthor, quoteId, quotedAuthor), listOf(d.rootId, d.replyPubkey, d.quoteId, d.quotePubkey))
        assertEquals(quotedAuthor, s.vm.quotedPubkey())
    }

    @Test fun draftRootComesFromTheLoadedParent() {
        val s = setup(null, mapOf("replyTo" to parentId))
        s.cache.value = mapOf(parentId to note(parentId, parentAuthor, listOf(listOf("e", rootId, "", "root"))))
        val d = s.vm.draftOf("x")
        assertEquals(rootId, d.rootId)
        assertEquals(parentAuthor, d.replyPubkey)
    }
}
