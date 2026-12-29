package com.nostrvault.service

import java.io.File
import java.io.FileOutputStream
import java.nio.file.Files
import java.nio.file.StandardCopyOption

/** Writes a file nothing else has a copy of: next to it and onto the disk first, then swapped in, so a cut-off write or a dead battery leaves the old one. */
internal object WholeFile {
    /** One writer per file at a time: the caller's lock. */
    fun write(file: File, text: String) {
        val next = File(file.parentFile, "${file.name}.new")
        FileOutputStream(next).use {
            it.write(text.toByteArray())
            it.fd.sync()
        }
        Files.move(next.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
    }
}
