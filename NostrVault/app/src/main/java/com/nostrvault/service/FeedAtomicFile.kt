package com.nostrvault.service

import java.io.File
import java.io.IOException

/**
 * Feed snapshot and tab-cache files are written whole or not at all: the text
 * goes to a temp file of its own in the same folder, which then replaces the
 * target in one rename. Written in place, a kill mid-write or two overlapping
 * writers (the periodic snapshot and pauseFeed's) left a torn file that
 * failed to decode, was deleted, and cost a cold load. iOS: `.atomic` writes
 * (#3845).
 */
internal object FeedAtomicFile {
    fun write(target: File, text: String) {
        val dir = target.absoluteFile.parentFile ?: throw IOException("no folder for ${target.name}")
        // Unique per write, so two writers never share a temp file.
        val tmp = File.createTempFile("${target.name}.", ".tmp", dir)
        try {
            tmp.writeText(text)
            if (!tmp.renameTo(target)) throw IOException("rename to ${target.name} failed")
        } finally {
            if (tmp.exists()) tmp.delete()
        }
    }
}
