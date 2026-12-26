package com.nostrvault.service

import java.io.File
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** A shared photo whose upload Android cut off by closing the app was dropped without a word (Tod, #4130). */
class UnfinishedUploadsTest {
    @get:Rule val tmp = TemporaryFolder()
    private val marker by lazy { File(tmp.root, "upload-unfinished") }

    @Test fun `an app closed mid-upload says so once on the next start`() {
        UnfinishedUploads(marker).apply { started(); started(); ended() }
        val next = UnfinishedUploads(marker)
        next.started()
        assertTrue(next.takeLeftOver())
        assertFalse(next.takeLeftOver())
    }

    @Test fun `finished uploads leave nothing to say`() {
        UnfinishedUploads(marker).apply { started(); started(); ended(); ended() }
        assertFalse(UnfinishedUploads(marker).takeLeftOver())
    }

    /** Source-level because the activity needs a device: last time's is read before a new share starts. */
    @Test fun `the launch says it before handling a share`() {
        val src = File("src/main/java/com/nostrvault/MainActivity.kt").readText()
        assertTrue(src.contains("mediaUploadManager.reportUnfinished()"))
        assertTrue(src.indexOf("mediaUploadManager.reportUnfinished()") < src.indexOf("handleShareIntent(intent)"))
    }
}
