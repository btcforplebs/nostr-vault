package com.nostrvault.fips

import android.graphics.BitmapFactory
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import com.nostrvault.ui.components.OgMetadata
import com.nostrvault.ui.components.parseOgMetadata
import com.nostrvault.ui.components.readPageHead
import dagger.hilt.EntryPoint
import dagger.hilt.InstallIn
import dagger.hilt.components.SingletonComponent
import java.io.IOException
import java.io.InputStream
import java.nio.charset.Charset
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import okhttp3.OkHttpClient

@EntryPoint
@InstallIn(SingletonComponent::class)
interface FipsPreviewsEntryPoint {
    fun fipsPreviews(): FipsPreviews
}

/**
 * What the cards of `.fips` links show, read over the mesh the way the in-app browser reads the page
 * ([MeshSiteFetcher] through [MeshSiteDoor]).
 *
 * A visit shows the site's owner this device's FIPS address, so nothing is asked until the reader taps a card
 * ([load]). Previews stay in memory only, picture included: after a restart every card waits for a tap again.
 */
@Singleton
class FipsPreviews internal constructor(
    private val door: (String, Int) -> MeshSiteIngress,
    private val scope: CoroutineScope,
    private val decode: (ByteArray) -> ImageBitmap?,
    private val fetcher: (door: (String, Int) -> MeshSiteIngress, client: OkHttpClient) -> MeshSiteFetcher,
) {
    @Inject constructor(door: MeshSiteDoor) : this(
        door::ingress,
        CoroutineScope(SupervisorJob() + Dispatchers.IO),
        ::smallPicture,
        { d, client -> MeshSiteFetcher(d, client = client) },
    )

    sealed interface State {
        data object Loading : State
        /** [loadingPicture]: the page has one, still on its way. */
        data class Loaded(val page: OgMetadata, val picture: ImageBitmap? = null, val loadingPicture: Boolean = false) : State
        /** No answer. */
        data object Unreached : State
        /** The site answered, with nothing a card can show. */
        data object Nothing : State
        /** The Mesh switch is off. The card never turns it on. */
        data object MeshOff : State
    }

    private val _states = MutableStateFlow<Map<String, State>>(emptyMap())
    /** By [siteOf] address. A site not in here was not asked. */
    val states: StateFlow<Map<String, State>> = _states.asStateFlow()

    /**
     * The reader tapped [site]'s card: read it, unless it is loaded or being read. [allowed] is asked before every
     * request, so link previews turned off stop a load on its way. Without [picture] only the page is read.
     */
    fun load(site: String, picture: Boolean, allowed: () -> Boolean) {
        if (siteOf(site) != site || !allowed()) return
        while (true) {
            val now = _states.value
            if (now[site].let { it is State.Loading || it is State.Loaded }) return
            if (_states.compareAndSet(now, trimmed(now - site) + (site to State.Loading))) break
        }
        scope.launch {
            val done = try {
                read(site, picture, allowed)
            } catch (_: Exception) {
                State.Unreached
            }
            // Stopped by the switch: as if never tapped.
            if (done == null) _states.update { it - site } else show(site, done)
        }
    }

    private fun show(site: String, state: State) = _states.update { it + (site to state) }

    private fun read(site: String, wantsPicture: Boolean, allowed: () -> Boolean): State? {
        val npub = FipsUrl.meshNpub(site) ?: return State.Unreached
        var ingress: MeshSiteIngress? = null
        var answered = false
        val client = MeshSiteFetcher.defaultClient.newBuilder().addInterceptor { chain ->
            if (!allowed()) throw IOException("link previews are off")
            chain.proceed(chain.request()).also { answered = true }
        }.build()
        val mesh = fetcher({ n, port -> (if (allowed()) door(n, port) else MeshSiteIngress.Failed).also { ingress = it } }, client)

        // Asked as a part of its page, so a redirect is only followed on the same site, and none is a page to show.
        val reply = mesh.fetch(npub, site, "GET", isMain = false, accept = "text/html,application/xhtml+xml")
        if (reply !is MeshSiteFetcher.Reply.Body) return when {
            !allowed() -> null
            ingress == MeshSiteIngress.MeshOff -> State.MeshOff
            answered -> State.Nothing
            else -> State.Unreached
        }
        val html = reply.stream.use { stream ->
            if (reply.status !in 200..299) return State.Nothing
            val charset = reply.charset?.let { runCatching { Charset.forName(it) }.getOrNull() } ?: Charsets.UTF_8
            readPageHead(stream.reader(charset))
        }
        val page = parseOgMetadata(html)
        val pictureSite = page.imageUrl?.takeIf { wantsPicture }?.let { pictureOn(site, it) }
        val words = !page.title.isNullOrBlank() || !page.description.isNullOrBlank()
        if (pictureSite == null) return if (words) State.Loaded(page) else State.Nothing
        if (words) show(site, State.Loaded(page, loadingPicture = true))
        val picture = try {
            readPicture(mesh, npub, pictureSite)
        } catch (_: Exception) {
            null
        }
        return if (words || picture != null) State.Loaded(page, picture) else State.Nothing
    }

    private fun readPicture(mesh: MeshSiteFetcher, npub: String, url: String): ImageBitmap? {
        val reply = mesh.fetch(npub, url, "GET", isMain = false, accept = "image/*") as? MeshSiteFetcher.Reply.Body ?: return null
        return reply.stream.use { stream ->
            if (reply.status !in 200..299 || !reply.mime.startsWith("image/", ignoreCase = true)) return null
            capped(stream, MAX_PICTURE_BYTES)?.let(decode)
        }
    }

    companion object {
        /** The most a card's picture may weigh. */
        const val MAX_PICTURE_BYTES = 8 shl 20
        /** How many links' previews are kept. */
        const val KEPT = 100
        /** The card's 72 dp picture on the densest screens. */
        private const val PICTURE_PX = 288

        /**
         * The address a `.fips` link's card reads, or null when it reads nothing: only `http(s)://<npub>.fips/…`
         * with a real npub, on the web's own port. The fragment names no other page.
         */
        fun siteOf(url: String): String? {
            val site = FipsUrl.siteUrl(url)?.substringBefore('#') ?: return null
            if (FipsUrl.portOf(site) != FipsUrl.MESH_PORT) return null
            return site.takeIf { MeshPortRoute.npubKey(FipsUrl.meshNpub(it).orEmpty()) != null }
        }

        /** The picture a page at [site] names, when it is on that same site; else null. */
        internal fun pictureOn(site: String, image: String): String? =
            FipsUrl.redirectTarget(image, site)?.takeIf { FipsUrl.sameSite(it, site) }

        /** [states] with room for one more: the oldest goes first, never one being read. */
        private fun trimmed(states: Map<String, State>): Map<String, State> {
            if (states.size < KEPT) return states
            val oldest = states.entries.firstOrNull { it.value !is State.Loading } ?: return states
            return states - oldest.key
        }

        /** All of [stream], or null past [max] bytes. */
        internal fun capped(stream: InputStream, max: Int): ByteArray? {
            val out = java.io.ByteArrayOutputStream()
            val buf = ByteArray(16 * 1024)
            while (true) {
                val n = stream.read(buf)
                if (n < 0) return out.toByteArray()
                if (out.size() + n > max) return null
                out.write(buf, 0, n)
            }
        }

        /** [bytes] as a picture no bigger than a card needs. */
        private fun smallPicture(bytes: ByteArray): ImageBitmap? {
            val size = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, size)
            var sample = 1
            while (minOf(size.outWidth, size.outHeight) / (sample * 2) >= PICTURE_PX) sample *= 2
            return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })?.asImageBitmap()
        }
    }
}
