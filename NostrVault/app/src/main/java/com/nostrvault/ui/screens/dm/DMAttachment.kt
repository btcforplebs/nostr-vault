package com.nostrvault.ui.screens.dm

import com.nostrvault.service.DMFileText
import java.net.URI

/**
 * Photos and videos in direct messages. A photo or video is uploaded to Blossom and its URL sent
 * on its own line of an ordinary DM (see DMThreadViewModel.sendMessage); the
 * thread shows such links as the photo. Same rules as iOS DMAttachment (#288).
 */
object DMAttachment {
    /** Image and GIF extensions, as iOS SupportedMediaFormats.imageOrGifExtensions. */
    private val imageOrGifExtensions = setOf(
        "jpg", "jpeg", "png", "webp", "heic", "avif", "tiff", "tif", "svg", "gif",
    )

    /** Video extensions, as iOS SupportedMediaFormats.videoExtensions. */
    private val videoExtensions = setOf("mp4", "mov", "webm", "m4v", "avi", "mkv", "3gp")

    /** A message split for display: its text without the media links, the photos, the videos, and locked files that are neither. */
    data class Parts(
        val text: String,
        val images: List<String>,
        val videos: List<String> = emptyList(),
        val files: List<String> = emptyList(),
    )

    /**
     * A video's link as it is sent: its Blossom URL with the file's extension
     * when it has none, so the other app (which tells videos by extension)
     * shows it as a video (iOS DMAttachment.videoLink).
     */
    fun videoLink(url: String, extension: String): String {
        val lastSegment = runCatching { URI(url).path }.getOrNull().orEmpty().substringAfterLast('/')
        return if (lastSegment.contains('.') || extension.isEmpty()) url else "$url.$extension"
    }

    /**
     * The photos [content] links, in order and without repeats, and the text
     * with those links taken out. Only http(s) links whose path ends in an
     * image or GIF extension count; anything else stays in the text as the
     * sender wrote it. A full stop or comma right after a link goes with it.
     * [withVideos] also takes out video links and other locked files (a DM
     * shows them; Live chat keeps them as text). [typed] are links the
     * message's NIP-92 `imeta` tags say are photos (false) or videos (true):
     * they count whatever their path, so a Blossom link with no extension
     * still shows (group chat UX item 1).
     */
    fun split(content: String, withVideos: Boolean = false, typed: Map<String, Boolean> = emptyMap()): Parts {
        val images = mutableListOf<String>()
        val videos = mutableListOf<String>()
        val files = mutableListOf<String>()
        // A locked file's link counts in brackets, after a tab or before punctuation too.
        val lines = (if (withVideos) DMFileText.apart(content) else content).split("\n").mapNotNull { line ->
            val kept = mutableListOf<String>()
            var removedAny = false
            for (word in line.split(" ")) {
                // A locked file (kind 15, DMFile) is a photo or video by its type, whatever its link's path says.
                val link = word.trim().trimEnd('.', ',')
                val locked = link.takeIf { com.nostrvault.service.DMFile.isFileLink(it) }
                val lockedAs = locked?.let(com.nostrvault.service.DMFile::label)
                val tagged = typed[link]
                val url = if (locked != null) locked.takeIf { lockedAs == "Photo" }
                    else if (tagged == false) link
                    else if (tagged == true) null
                    else mediaUrl(link, imageOrGifExtensions)
                val video = when {
                    lockedAs == "Video" -> locked.takeIf { withVideos }
                    tagged == true -> link.takeIf { withVideos }
                    url == null && locked == null && withVideos -> mediaUrl(link, videoExtensions)
                    else -> null
                }
                val file = locked?.takeIf { withVideos && url == null && video == null }
                if (url != null) {
                    if (url !in images) images.add(url)
                    removedAny = true
                } else if (video != null) {
                    if (video !in videos) videos.add(video)
                    removedAny = true
                } else if (file != null) {
                    if (file !in files) files.add(file)
                    removedAny = true
                } else {
                    kept.add(word)
                }
            }
            if (!removedAny) return@mapNotNull line
            val rest = kept.joinToString(" ").trim { it == ' ' || it == '\t' }
            rest.ifEmpty { null }
        }
        if (images.isEmpty() && videos.isEmpty() && files.isEmpty()) return Parts(content, emptyList())
        return Parts(lines.joinToString("\n").trim(), images, videos, files)
    }

    /** A locked audio or other file as a message shows it: "Audio · 2.1 MB". */
    fun fileLine(link: String): String {
        val size = com.nostrvault.service.DMFile.parseFileLink(link)?.size
        return com.nostrvault.service.DMFile.label(link) + if (size != null) " · ${dmVideoSize(size)}" else ""
    }

    private fun mediaUrl(word: String, extensions: Set<String>): String? {
        val token = word.trim()
        if (token.isEmpty()) return null
        val uri = runCatching { URI(token) }.getOrNull() ?: return null
        val scheme = uri.scheme?.lowercase()
        if (scheme != "https" && scheme != "http") return null
        if ((uri.host ?: uri.rawAuthority).isNullOrEmpty()) return null
        val lastSegment = uri.path.orEmpty().substringAfterLast('/')
        if (!lastSegment.contains('.')) return null
        val ext = lastSegment.substringAfterLast('.').lowercase()
        return if (ext in extensions) token else null
    }
}
