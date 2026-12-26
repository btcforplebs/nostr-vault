package com.nostrvault.service.nsitehost

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** Ports, switches and the saved list, as the iPhone's `NsiteSitesTests`. */
class NsiteBookTest {
    @get:Rule val tmp = TemporaryFolder()

    private fun allOn(vararg names: String) = book(*names).let { b -> b.copy(sites = b.sites.map { it.copy(on = true) }) }

    @Test
    fun `the root keeps 8080 and named sites count up from 12001`() {
        assertEquals(listOf(8080, 12001, 12002), book("", "blog", "shop").sites.map { it.port })
        assertEquals(listOf(12001, 8080), book("blog", "").sites.map { it.port })
    }

    @Test
    fun `a port never goes to another site`() {
        val gone = book("", "blog", "shop").copy(sites = emptyList())
        assertEquals(12003, gone.add(ME, "new", "New", ver("n")).sites.single().port)
        assertEquals("its own port again", 12001, gone.add(ME, "blog", "Blog", ver("b")).sites.single().port)
        assertEquals("another account's root doesn't take over the 8080 link", 12003, gone.add(OTHER, "", "Theirs", ver("o")).sites.single().port)
    }

    @Test
    fun `no port left and no doubles`() {
        val full = NsiteBook(ports = mapOf("x:y" to 16383))
        assertSame(full, full.add(ME, "blog", "Blog", ver("b")))
        val one = book("blog")
        assertSame(one, one.add(ME, "blog", "Again", ver("z")))
    }

    @Test
    fun `saved and read back, and a broken list is not taken for an empty one`() {
        val at = tmp.newFolder().resolve("sites.json")
        val file = NsiteBookFile(at)
        assertEquals("no file yet", NsiteBook(), file.load())
        val b = book("", "blog").edit(key("blog")) { it.copy(on = true) }.withStart(true, setOf(key("blog")))
        file.save(b)
        assertEquals(b, file.load())
        at.writeText("{")
        assertThrows(Exception::class.java) { file.load() }
        assertEquals("{", at.readText())
    }

    @Test
    fun `nothing starts with the app unless asked, and then only what is on now`() {
        val b = allOn("a", "b")
        assertFalse(b.startWithApp)
        assertEquals(emptyList<NsiteSite>(), b.toStart)
        assertEquals(listOf("b"), b.withStart(true, setOf(key("b"))).toStart.map { it.d })
        assertEquals("turning it off changes no switch", listOf(true, true), b.withStart(false, emptySet()).sites.map { it.on })
        val many = Array(9) { "s$it" }
        assertEquals(NsiteHostLogic.MAX_ON, allOn(*many).withStart(true, many.map { key(it) }.toSet()).toStart.size)
        assertEquals(listOf("s8"), allOn(*many).withStart(true, setOf(key("s8"))).toStart.map { it.d })
    }
}
