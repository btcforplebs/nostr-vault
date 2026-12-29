package com.nostrvault.ui.components

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/** Shapes seen before are known on the first draw after a restart. iOS: MediaShapeStoreTests. */
class MediaShapeStoreTest {
    @get:Rule val folder = TemporaryFolder()
    private val url = "https://example.com/a.jpg"
    private val other = "https://example.com/b.jpg"
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val file: File get() = File(folder.root, "caches/media_shapes.txt")

    @Before fun reset() = MediaAspectCache.clear()

    @After fun done() {
        scope.cancel()
        MediaAspectCache.clear()
    }

    private fun launch(delayMs: Long = 20) = MediaShapeStore(file, scope, delayMs)

    private fun write(text: String) {
        file.parentFile!!.mkdirs()
        file.writeText(text)
    }

    /** What a new start of the app knows. */
    private fun relaunched(): MediaShapeStore = runBlocking { launch().also { it.loading.join() } }

    private fun saveOld(count: Int) = write((0 until count).joinToString("\n") { "${MediaShapeStore.key("https://example.com/old$it")} 1.5 1" })

    @Test fun `a shape is known after a restart`() = runBlocking {
        val first = launch()
        first.put(url, 0.75f)
        first.settle()
        assertEquals(0.75f, relaunched().get(url)!!, 1e-4f)
        assertNull(relaunched().get(other))
    }

    @Test fun `a shape seen before the file was read does not replace the file`() = runBlocking {
        launch().run { put(url, 0.75f); settle() }
        launch().run { put(other, 2f); settle() }
        assertEquals(0.75f, relaunched().get(url)!!, 1e-4f)
        assertEquals(2f, relaunched().get(other)!!, 1e-4f)
    }

    @Test fun `shapes after a save are saved too`() = runBlocking {
        val first = launch()
        first.put(url, 0.75f)
        first.settle()
        first.put(other, 2f)
        first.settle()
        assertEquals(2f, relaunched().get(other)!!, 1e-4f)
    }

    @Test fun `a damaged file is unknown and is replaced`() = runBlocking {
        for (text in listOf("", "not a list", "a b c\n1 2", "\u0000\u0001\n\n", "${MediaShapeStore.key(url)} x 1")) {
            write(text)
            val shapes = relaunched()
            assertNull(text, shapes.get(url))
            shapes.put(url, 1.5f)
            shapes.settle()
            assertEquals(text, 1.5f, relaunched().get(url)!!, 1e-4f)
        }
    }

    @Test fun `nonsense shapes in the file are unknown`() {
        for (bad in listOf("-1", "0", "1e-30", "1e30", "100000", "NaN", "Infinity")) {
            write("${MediaShapeStore.key(url)} $bad 1\n${MediaShapeStore.key(other)} 2 1")
            assertNull(bad, relaunched().get(url))
            assertEquals(bad, 2f, relaunched().get(other)!!, 1e-4f)
        }
    }

    @Test fun `an oversized file is not read`() {
        write("${MediaShapeStore.key(url)} 2 1\n" + " ".repeat(MediaShapeStore.MAX_FILE_BYTES.toInt()))
        assertNull(relaunched().get(url))
    }

    @Test fun `only the newest are kept, and a full list is read back`() = runBlocking {
        val extra = 5
        write((0 until MediaShapeStore.MAX_ENTRIES + extra).joinToString("\n") { "${MediaShapeStore.key("https://example.com/$it")} 0.33333334 $it" })
        val shapes = relaunched()
        assertNull(shapes.get("https://example.com/${extra - 1}"))
        assertNotNull(shapes.get("https://example.com/$extra"))
        shapes.put(url, 1.5f)
        shapes.settle()
        assertEquals(MediaShapeStore.MAX_ENTRIES, file.readLines().size)
        assertEquals(1.5f, relaunched().get(url)!!, 1e-4f)
    }

    @Test fun `the file does not name the link`() = runBlocking {
        launch().run { put(url, 1.5f); settle() }
        assertFalse(file.readText().contains("example"))
    }

    // ---- Factory Reset (iOS: Delete Account) ----

    private suspend fun assertEmptyLater(shapes: MediaShapeStore, why: String) {
        delay(120) // long after any save that was due
        assertFalse(why, file.exists())
        assertEquals(why, emptyList<String>(), file.parentFile?.list().orEmpty().toList())
        assertNull(why, shapes.get(url))
        assertNull(why, shapes.get("https://example.com/old1"))
    }

    @Test fun `forgetting with a save pending clears the file`() = runBlocking {
        saveOld(200)
        val shapes = relaunched()
        shapes.put(url, 0.75f)
        shapes.forget()
        assertEmptyLater(shapes, "pending")
    }

    @Test fun `forgetting at any moment of a save clears the file`() = runBlocking {
        for (wait in 14L..34L step 2) {
            saveOld(3000)
            val shapes = relaunched()
            shapes.put(url, 0.75f)
            delay(wait)
            shapes.forget()
            assertEmptyLater(shapes, "$wait ms")
        }
    }

    @Test fun `forgetting while the file is still being read clears it`() = runBlocking {
        repeat(5) {
            saveOld(4000)
            val shapes = launch()
            shapes.forget()
            assertEmptyLater(shapes, "reading")
        }
    }

    @Test fun `a picture drawn after forgetting saves only itself`() = runBlocking {
        saveOld(200)
        val shapes = relaunched()
        shapes.forget()
        shapes.put(other, 2f)
        shapes.settle()
        assertEquals(1, file.readLines().size)
        assertEquals(2f, relaunched().get(other)!!, 1e-4f)
    }

    // ---- The cache the rows ask ----

    @Test fun `the rows ask the saved shapes, and forgetting empties both`() = runBlocking {
        launch().run { put(url, 0.75f); settle() }
        MediaAspectCache.saved = relaunched()
        assertEquals(0.75f, knownAspectRatio(emptyList(), url)!!, 1e-4f)
        MediaAspectCache.put(other, 2f)
        MediaAspectCache.forget()
        assertNull(MediaAspectCache.get(url))
        assertNull(MediaAspectCache.get(other))
        assertFalse(file.exists())
    }

    /** Wiring, source-level: read at launch, forgotten on Factory Reset once the wipe is done. */
    @Test fun `the app reads them at launch and Factory Reset forgets them`() {
        val main = "src/main/java/com/nostrvault/"
        assertTrue(File(main + "NostrVaultApp.kt").readText().contains("MediaAspectCache.open(cacheDir)"))
        val reset = File(main + "ui/screens/settings/AdvancedSettingsScreen.kt").readText().substringAfter("fun factoryReset(").substringBefore("onDone()\n")
        assertTrue(reset.substringAfter("configStore.resetApp()").contains("MediaAspectCache.forget()"))
    }
}
