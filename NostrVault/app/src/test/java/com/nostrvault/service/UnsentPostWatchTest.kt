package com.nostrvault.service

import android.content.Context
import android.content.SharedPreferences
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.DeletedNotesStore
import com.nostrvault.relay.HavenConfig
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkObject
import kotlinx.coroutines.flow.MutableStateFlow
import org.junit.After
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/** Reads the relay's own file: each given-up post is told once, also across restarts, and a deleted one never. */
class UnsentPostWatchTest {
    @get:Rule val tmp = TemporaryFolder()
    private val late = UnsentPosts.KEPT_SECONDS + 1
    private var told: Set<String> = emptySet()
    private val deleted = mockk<DeletedNotesStore>()

    @Before fun setUp() {
        mockkObject(DeletedNotesStore.Companion)
        every { DeletedNotesStore.shared } returns deleted
        every { deleted.contains(any(), any()) } returns false
    }

    @After fun tearDown() = unmockkObject(DeletedNotesStore.Companion)

    private fun watch(): UnsentPostWatch {
        val editor = mockk<SharedPreferences.Editor>(relaxed = true)
        every { editor.putStringSet(any(), any()) } answers { told = secondArg<Set<String>>().toSet(); editor }
        val prefs = mockk<SharedPreferences> { every { getStringSet(any(), any()) } answers { told }; every { edit() } returns editor }
        val context = mockk<Context> { every { getSharedPreferences(any(), any()) } returns prefs }
        val store = mockk<ConfigStore> { every { config } returns MutableStateFlow(HavenConfig(relayDataDir = tmp.root.path)) }
        return UnsentPostWatch(context, store, mockk(relaxed = true), mockk())
    }

    private fun queue(next: Long = 0) = File(tmp.root, UnsentPosts.FILE)
        .writeText("""[{"event":{"id":"a","pubkey":"p","kind":1,"content":"hello","tags":[]},"queued_at":0,"next_at":$next}]""")

    @Test fun `a post that ran out while the app was closed is told once`() {
        queue()
        val first = watch()
        assertTrue(first.look(late)!!.contains("hello"))
        assertNull(first.look(late + 60))
        assertNull("after a restart", watch().look(late + 120))
    }

    @Test fun `a post dropped between two looks is told`() {
        queue(next = late + 60)
        val w = watch()
        assertNull(w.look(late - 600))
        File(tmp.root, UnsentPosts.FILE).writeText("null")
        assertTrue(w.look(late + 30)!!.contains("hello"))
        assertNull(w.look(late + 90))
    }

    @Test fun `a deleted post, or no file, says nothing`() {
        assertNull(watch().look(late))
        every { deleted.contains("a", "p") } returns true
        queue()
        assertNull(watch().look(late))
    }
}
