package com.nostrvault.service

import android.util.Log
import java.io.File
import java.io.IOException

/**
 * Remembers across a killed app that an upload was running. Uploads live in memory only, so one that Android cut off
 * was dropped without a word. [marker] exists while any runs.
 */
internal class UnfinishedUploads(private val marker: File) {
    /** Read once, before this run's first upload puts the marker back. */
    private var leftOver = marker.delete()
    private var running = 0

    @Synchronized fun started() {
        if (running++ == 0) try {
            marker.createNewFile()
        } catch (e: IOException) {
            Log.w("UnfinishedUploads", "no marker: ${e.message}")
        }
    }

    @Synchronized fun ended() {
        if (--running == 0) marker.delete()
    }

    /** True once, when the app was closed during an upload last time. */
    @Synchronized fun takeLeftOver(): Boolean = leftOver.also { leftOver = false }

    companion object {
        const val MESSAGE = "An upload didn't finish. Share it again."
    }
}
