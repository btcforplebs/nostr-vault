package com.nostrvault.ui.screens

import com.nostrvault.service.BlobDescriptor
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.Surface1
import kotlinx.serialization.json.Json
import okhttp3.OkHttpClient
import okhttp3.Request

/** What a media server said when Media asked it which files it holds. */
internal sealed interface MediaServerList {
    data class Files(val blobs: List<BlobDescriptor>) : MediaServerList

    /** It answered, but lists nothing to us: no `/list` on this server, or not allowed. Asking again won't help. */
    data object NotOffered : MediaServerList

    /** No answer, an error on its side, or something that isn't a list. */
    data object NoAnswer : MediaServerList

    companion object {
        /** Asks [server] for [pubkey]'s files (Blossom `/list`). Blocks; call it off the main thread. */
        fun ask(client: OkHttpClient, json: Json, server: String, pubkey: String): MediaServerList = try {
            client.newCall(Request.Builder().url("$server/list/$pubkey").get().build()).execute().use { response ->
                when {
                    response.isSuccessful -> Files(json.decodeFromString<List<BlobDescriptor>>(response.body?.string().orEmpty()))
                    response.code == 408 || response.code == 429 || response.code >= 500 -> NoAnswer
                    else -> NotOffered
                }
            }
        } catch (_: Exception) {
            NoAnswer
        }
    }
}

/** The line that names the [servers] that didn't answer, or null when all did. */
internal fun serversNotAnsweringLine(servers: List<String>): String? {
    val names = servers.map { it.substringAfter("://").substringBefore('/') }.distinct()
    val who = when (names.size) {
        0 -> return null
        1 -> names[0]
        2 -> "${names[0]} and ${names[1]}"
        else -> "${names[0]}, ${names[1]} and ${names.size - 2} more"
    }
    return "$who didn't answer. Files stored only there aren't shown."
}

/** Under Media's buttons while a server didn't answer the last load; pull to refresh asks again. */
@Composable
internal fun ServersNotAnsweringNotice(servers: List<String>) {
    val line = serversNotAnsweringLine(servers) ?: return
    Surface(
        color = Surface1,
        shape = RoundedCornerShape(12.dp),
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp)
            .padding(bottom = 8.dp)
            .semantics { liveRegion = LiveRegionMode.Polite },
    ) {
        Text(line, color = SecondaryText, fontSize = 13.sp, modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp))
    }
}
