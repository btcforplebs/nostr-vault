package com.nostrvault.service

import com.nostrvault.data.model.MuteList
import kotlinx.coroutines.CancellationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonPrimitive

/**
 * The private part of a list the account keeps (bookmarks 10003, groups 10009, podcasts 10054): a JSON array of tags
 * encrypted to the account itself. A signer can answer with nothing, an error text or the text it was given, so an
 * answer is checked both ways and a part that couldn't be opened or sealed is never written over.
 * Same rules as Apple's `ListMerge.sealed` and the lists' own `privateTags`.
 */
internal object PrivateListPart {
    /**
     * [plaintext] as tags; null when it isn't a JSON array of string arrays. Blank is null too, not "no entries"
     * (that is "[]"): taking a signer's empty answer for an empty list wrote over every private entry.
     */
    fun tags(plaintext: String): List<List<String>>? {
        val array = runCatching { Json.parseToJsonElement(plaintext) }.getOrNull() as? JsonArray ?: return null
        return array.map { entry ->
            val tag = entry as? JsonArray ?: return null
            tag.map { v -> (v as? JsonPrimitive)?.takeIf { it.isString }?.content ?: return null }
        }
    }

    /** [content]'s tags: none when it is empty, null when it can't be opened. [decrypt] takes the text and whether it is NIP-04. */
    suspend fun open(content: String, decrypt: suspend (String, Boolean) -> String?): List<List<String>>? {
        if (content.isBlank()) return emptyList()
        return attempt { decrypt(content, MuteList.isNip04(content)) }?.let(::tags)
    }

    /**
     * [plaintext] encrypted, or null when the answer can't be published: it isn't in the scheme asked for, it can be
     * read as it is, or it doesn't open again to exactly what went in.
     */
    suspend fun sealed(
        plaintext: String,
        nip04: Boolean,
        decrypt: suspend (String, Boolean) -> String?,
        encrypt: suspend (String, Boolean) -> String?,
    ): String? {
        val encrypted = attempt { encrypt(plaintext, nip04) }
        if (encrypted.isNullOrBlank() || MuteList.isNip04(encrypted) != nip04) return null
        if (MuteList.privateTags(encrypted) != null) return null
        return encrypted.takeIf { attempt { decrypt(encrypted, nip04) } == plaintext }
    }

    /** [block]'s answer, or null when it throws; cancellation still cancels. */
    private suspend fun attempt(block: suspend () -> String?): String? = try {
        block()
    } catch (e: CancellationException) {
        throw e
    } catch (_: Exception) {
        null
    }
}
