package com.nostrvault.ui.components

import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.TrustRankCopy
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.DiscoveryReachStore
import com.nostrvault.service.TrustRankCopyStore
import com.nostrvault.ui.screens.settings.ExportFile
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkStatic
import io.mockk.unmockkStatic
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.OutputStream
import java.util.TimeZone

/** "Save ranking for the web": only the active account's file, only when it checks out, and never half of it unsaid. */
@OptIn(ExperimentalCoroutinesApi::class)
class SaveRankingTest {
    @get:Rule val tmp = TemporaryFolder()
    private val me = "a".repeat(64)
    private val other = "b".repeat(64)
    private val dir by lazy { tmp.newFolder("db") }
    private val cache by lazy { tmp.newFolder("cache") }
    private val account = MutableStateFlow(me)

    /** The picked file: empty as the picker makes it, null once deleted. */
    private var held: ByteArray? = ByteArray(0)
    private var deletable = true
    private var readable = true
    /** How many of the next writes break after a few bytes, and whether only closing them does. */
    private var breaks = 0
    private var breaksOnClose = false

    private fun open(mode: String): OutputStream {
        if (mode == "wt") held = ByteArray(0)
        val broken = breaks > 0
        if (broken) breaks--
        return object : ByteArrayOutputStream() {
            override fun write(b: ByteArray, off: Int, len: Int) {
                super.write(b, off, if (broken) minOf(len, 9) else len)
                held = toByteArray()
                if (broken && !breaksOnClose) throw IOException("ENOSPC")
            }
            override fun close() { if (broken && breaksOnClose) throw IOException("ENOSPC") }
        }
    }

    private fun input() = if (readable) held?.let { ByteArrayInputStream(it) } ?: throw IOException("gone") else throw IOException("no")
    private fun delete() = if (deletable) { held = null; true } else throw UnsupportedOperationException()

    private fun ranking(who: String) =
        """{"version":2, "account":"$who","builtAt":1798000000,"maxHop":3,"floor":45,"unknown":[1],"people":[["${"c".repeat(64)}",88.5,1]]}"""

    private fun put(text: String, who: String = me) = File(dir, TrustRankCopyStore.fileName(who)).writeText(text)

    private fun save(who: String? = me, active: () -> String = { account.value }) = RankFile.save(
        who, active, { File(dir, TrustRankCopyStore.fileName(it)) },
        RankFile.Dest(::input, ::open) { delete() }, { File.createTempFile("ranking", null, cache) },
    ).also { assertEquals("no copy stays behind", emptyList<String>(), cache.list()!!.toList()) }

    @Test fun `the saved file is the same bytes`() {
        put(ranking(me))
        assertEquals(RankFile.SAVED, save())
        assertEquals(ranking(me), held!!.decodeToString())
        assertEquals("the app's own file stays", ranking(me), File(dir, TrustRankCopyStore.fileName(me)).readText())
    }

    @Test fun `the name has the day it was ranked and no key`() =
        assertEquals("Nostr Vault ranking 2026-12-23.json", RankFile.name(1_798_000_000, TimeZone.getTimeZone("UTC")))

    @Test fun `a missing, damaged or mislabelled ranking saves nothing`() {
        put(ranking(other), other)
        assertEquals("only another account has one", RankFile.UNREADABLE, save())
        for (bad in listOf(ranking(other), ranking(me).dropLast(5), ranking(me).replace("88.5", "188.5"), "")) {
            put(bad)
            held = ByteArray(0)
            assertEquals(RankFile.UNREADABLE, save())
            assertNull("the picker's empty file goes", held)
        }
    }

    @Test fun `a switch behind the picker saves neither account's file`() {
        put(ranking(me)); put(ranking(other), other)
        account.value = other
        assertEquals(RankFile.SWITCHED, save())
        assertNull(held)
    }

    @Test fun `a switch while the file is read saves nothing`() {
        put(ranking(me)); put(ranking(other), other)
        val seen = ArrayDeque(listOf(me, other))
        assertEquals(RankFile.SWITCHED, save { seen.removeFirst() })
        assertNull(held)
    }

    @Test fun `nobody knowing whose picker it was saves nothing`() {
        put(ranking(me))
        assertEquals(RankFile.INTERRUPTED, save(who = null))
        assertNull(held)
    }

    @Test fun `nothing saved leaves a file that was already there alone`() {
        put(ranking(me))
        held = "mine".toByteArray()
        account.value = other
        assertEquals(RankFile.SWITCHED, save())
        assertEquals("mine", held!!.decodeToString())
    }

    @Test fun `a full disk says so and removes the half file`() {
        put(ranking(me))
        for (onClose in listOf(false, true)) {
            held = ByteArray(0); breaks = 1; breaksOnClose = onClose
            assertEquals(RankFile.FAILED, save())
            assertNull(held)
        }
    }

    @Test fun `a half file that can't be deleted is emptied`() {
        put(ranking(me))
        breaks = 1; deletable = false
        assertEquals(RankFile.FAILED, save())
        assertArrayEquals(ByteArray(0), held)
    }

    @Test fun `a half file that can be neither deleted nor emptied is named`() {
        put(ranking(me))
        deletable = false
        val dest = RankFile.Dest(::input, { if (it == "wt") throw IOException("no") else { breaks = 1; open(it) } }) { delete() }
        assertEquals(RankFile.LEFT_HALF, RankFile.save(me, { me }, { File(dir, TrustRankCopyStore.fileName(it)) }, dest) { tmp.newFile() })
        assertNull("what is left doesn't read as a ranking", TrustRankCopy.parse(held!!.decodeToString(), me))
    }

    @Test fun `a failed replace puts the old file back, or says it is damaged`() {
        put(ranking(me))
        held = "older".toByteArray(); breaks = 1
        assertEquals(RankFile.FAILED, save())
        assertEquals("older", held!!.decodeToString())
        breaks = 2
        assertEquals(RankFile.DAMAGED, save())
        held = "older".toByteArray()
        assertEquals(RankFile.SAVED, save())
        assertEquals(ranking(me), held!!.decodeToString())
    }

    @Test fun `a file nobody can check is not written over`() {
        put(ranking(me))
        held = "older".toByteArray(); readable = false
        assertEquals(ExportFile.UNREADABLE, save())
        assertEquals("older", held!!.decodeToString())
    }

    // The model, with the real store reading real files.

    @Before fun setUp() { Dispatchers.setMain(UnconfinedTestDispatcher()); mockkStatic(DocumentsContract::class) }
    @After fun tearDown() { unmockkStatic(DocumentsContract::class); Dispatchers.resetMain() }

    private val shown = MutableStateFlow<TrustRankCopy?>(null)
    private val uri = mockk<Uri>()

    private fun model(): SaveRankingViewModel {
        val files = mockk<ContentResolver> {
            every { openInputStream(uri) } answers { input() }
            every { openOutputStream(uri, any()) } answers { open(secondArg()) }
        }
        every { DocumentsContract.deleteDocument(files, uri) } answers { delete() }
        val config = mockk<ConfigStore>(relaxed = true) {
            every { this@mockk.config } returns MutableStateFlow(HavenConfig(relayDataDir = dir.path))
            every { activeAccountHexPubkey } returns account
        }
        val context = mockk<Context> { every { contentResolver } returns files; every { cacheDir } returns cache }
        val reach = mockk<DiscoveryReachStore> { every { copy } returns shown }
        return SaveRankingViewModel(context, config, TrustRankCopyStore(config), reach, CoroutineScope(Dispatchers.Default))
    }

    private fun SaveRankingViewModel.said() = runBlocking { withTimeout(5_000) { status.first { it != null }.also { busy.first { !it } } } }

    @Test fun `the button shows only for the active account's ranking`() {
        val model = model()
        assertFalse(model.canSave.value)
        shown.value = TrustRankCopy.parse(ranking(me), me)
        assertTrue(model.canSave.value)
        account.value = other
        assertFalse(model.canSave.value)
    }

    @Test fun `a press asks for a place, then saves there`() {
        put(ranking(me))
        val model = model()
        var asked: String? = null
        model.ask { who, _ -> asked = who }
        runBlocking { withTimeout(5_000) { model.busy.first { !it } } }
        assertNull(model.status.value)
        assertEquals(me, asked)
        model.save(asked, uri)
        assertEquals(RankFile.SAVED, model.said())
        assertEquals(ranking(me), held!!.decodeToString())
        account.value = other
        runBlocking { withTimeout(5_000) { model.status.first { it == null } } } // The other account isn't told.
    }

    @Test fun `switching with the picker open saves nothing and says so`() {
        put(ranking(me)); put(ranking(other), other)
        val model = model()
        account.value = other
        model.save(me, uri)
        assertEquals(RankFile.SWITCHED, model.said())
        assertNull(held)
    }

    @Test fun `a ranking that no longer reads opens no picker`() {
        put(ranking(me).dropLast(3))
        val model = model()
        model.ask { _, _ -> throw AssertionError("asked") }
        assertEquals(RankFile.UNREADABLE, model.said())
        model.closed()
        runBlocking { withTimeout(5_000) { model.status.first { it == null } } }
    }

    @Test fun `a device with no file picker says so`() {
        put(ranking(me))
        val model = model()
        model.ask { _, _ -> throw android.content.ActivityNotFoundException() }
        assertEquals(RankFile.NO_PICKER, model.said())
    }
}
