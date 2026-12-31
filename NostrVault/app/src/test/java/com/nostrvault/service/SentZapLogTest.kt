package com.nostrvault.service

import com.nostrvault.data.model.FakeZaps
import com.nostrvault.data.model.ZapDay
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** The log of zaps sent from this phone: per account, 48 hours, gone with the account. */
class SentZapLogTest {
    private val z = FakeZaps
    private val dir = Files.createTempDirectory("sent-zaps").toFile()
    private var now = z.NOW
    private val here = mutableSetOf(z.me, z.alice)
    /** Unconfined: a write is done when [SentZapLog.paid] returns. */
    private fun log() = SentZapLog(dir, { it in here }, Dispatchers.Unconfined) { now }
    private fun SentZapLog.all(account: String) = runBlocking { sent(account, 0) }
    private fun file(account: String) = File(dir, "${SentZapLog.FOLDER}/$account.json")

    @After fun tearDown() { dir.deleteRecursively() }

    @Test fun `each account has its own, and it outlives the app being closed`() {
        val log = log()
        log.paid(z.me, z.invoice(21, 'z'), 21)
        log.paid(z.me, z.invoice(21, 'z'), 21)
        log.paid(z.alice, z.invoice(100, 'x'), 100)
        assertEquals(listOf(ZapDay.Logged(z.hash('z'), 21, now)), log().all(z.me))
        assertEquals(listOf(100L), log().all(z.alice).map { it.sats })
        assertEquals("the dashboard hears of it", 3, log.version)
    }

    @Test fun `only time, sats and payment hash are kept`() {
        log().paid(z.me, z.invoice(21, 'z'), 21)
        assertEquals("""[{"at":$now,"sats":21,"hash":"${z.hash('z')}"}]""", file(z.me).readText())
    }

    @Test fun `after 48 hours an entry is gone from the disk, whoever looks`() {
        log().paid(z.me, z.invoice(21, 'z'), 21)
        now += SentZapLog.KEEP_SECONDS
        log().paid(z.me, z.invoice(5, 'x'), 5)
        assertEquals(2, log().all(z.me).size)
        now += 1
        assertEquals(listOf(5L), log().all(z.me).map { it.sats })
        assertFalse(z.hash('z') in file(z.me).readText())
        now += SentZapLog.KEEP_SECONDS
        log().all(z.alice)
        assertFalse("another account's look drops it too", file(z.me).exists())
    }

    @Test fun `removing the account takes it, and a late receipt doesn't bring it back`() {
        val log = log()
        log.paid(z.me, z.invoice(21, 'z'), 21)
        log.paid(z.alice, z.invoice(100, 'x'), 100)
        here -= z.me
        SentZapLog.forget(dir, z.me)
        log.paid(z.me, z.invoice(5, 'y'), 5)
        assertFalse(file(z.me).exists())
        assertTrue(file(z.alice).exists())
    }

    @Test fun `a file that can't be read is an empty log`() {
        file(z.me).apply { parentFile!!.mkdirs(); writeText("not json") }
        assertEquals(emptyList<ZapDay.Logged>(), log().all(z.me))
        log().paid(z.me, z.invoice(21, 'z'), 21)
        assertEquals(1, log().all(z.me).size)
    }
}
