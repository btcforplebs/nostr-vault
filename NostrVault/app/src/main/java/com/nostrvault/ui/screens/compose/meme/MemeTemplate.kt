package com.nostrvault.ui.screens.compose.meme

import com.nostrvault.data.gif.NostrBuildGif
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import java.util.concurrent.TimeUnit

/**
 * A picture a meme is written on: one of Imgflip's top 100 templates, or a
 * GIF from the GIF search (which stays animated). iOS: MemeTemplate.swift.
 */
data class MemeTemplate(
    val id: String,
    val name: String,
    /** The full-size picture the editor draws on. */
    val imageUrl: String,
    /** What the picker grid shows. */
    val thumbnailUrl: String,
    /** Width / height, so a cell holds its shape before it loads. */
    val aspectRatio: Float,
    /** How many text boxes it was made for (Imgflip's box_count); the editor starts with up to 3. */
    val boxCount: Int,
    val isGif: Boolean,
) {
    companion object {
        fun fromGif(gif: NostrBuildGif) = MemeTemplate(
            id = "gif:${gif.id}",
            name = gif.title.ifBlank { "GIF" },
            imageUrl = gif.url,
            thumbnailUrl = gif.stillUrl ?: gif.previewUrl,
            aspectRatio = if (gif.aspectRatio > 0.05f) gif.aspectRatio else 1f,
            boxCount = 2,
            isGif = true,
        )
    }
}

/**
 * Imgflip's free list of the 100 most-captioned templates
 * (`api.imgflip.com/get_memes`). Fetched once per launch and filtered on the
 * device: the paid search API is never called.
 */
object ImgflipTemplates {
    const val ENDPOINT = "https://api.imgflip.com/get_memes"
    const val FAILED = "Couldn't load meme templates. Check your connection and try again."

    private val json = Json { ignoreUnknownKeys = true }
    private val client = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(20, TimeUnit.SECONDS)
        .build()
    private val lock = Mutex()
    @Volatile private var cached: List<MemeTemplate>? = null

    @Serializable private data class Body(val success: Boolean = false, val data: Payload? = null)
    @Serializable private data class Payload(val memes: List<Meme> = emptyList())
    @Serializable private data class Meme(
        val id: String,
        val name: String,
        val url: String,
        val width: Int = 0,
        val height: Int = 0,
        val box_count: Int? = null,
    )

    suspend fun top100(): List<MemeTemplate> = lock.withLock {
        cached?.let { return@withLock it }
        val list = withContext(Dispatchers.IO) {
            val request = Request.Builder().url(ENDPOINT).header("Accept", "application/json").build()
            client.newCall(request).execute().use { resp ->
                if (!resp.isSuccessful) throw java.io.IOException(FAILED)
                decode(resp.body?.string().orEmpty())
            }
        }
        cached = list
        list
    }

    fun decode(body: String): List<MemeTemplate> {
        val parsed = json.decodeFromString(Body.serializer(), body)
        val memes = parsed.data?.memes
        if (!parsed.success || memes == null) throw java.io.IOException(FAILED)
        return memes.mapNotNull { m ->
            // Only Imgflip's own image host, and only over https.
            val url = m.url.toHttpUrlOrNull() ?: return@mapNotNull null
            if (url.scheme != "https" || !(url.host == "imgflip.com" || url.host.endsWith(".imgflip.com"))) return@mapNotNull null
            if (m.width <= 0 || m.height <= 0) return@mapNotNull null
            MemeTemplate(
                id = "imgflip:${m.id}",
                name = m.name,
                imageUrl = m.url,
                thumbnailUrl = m.url,
                aspectRatio = m.width.toFloat() / m.height,
                boxCount = maxOf(1, m.box_count ?: 2),
                isGif = false,
            )
        }
    }

    /** Every typed word has to appear in the name. */
    fun filter(templates: List<MemeTemplate>, query: String): List<MemeTemplate> {
        val words = query.lowercase().split(Regex("\\s+")).filter { it.isNotEmpty() }
        if (words.isEmpty()) return templates
        return templates.filter { t -> val n = t.name.lowercase(); words.all { n.contains(it) } }
    }
}
