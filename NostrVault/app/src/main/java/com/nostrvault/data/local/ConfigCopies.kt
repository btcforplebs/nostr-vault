package com.nostrvault.data.local

import java.io.File

/**
 * The copies of a config that could not be read ([CONFIG_SET_ASIDE]). They are kept for recovery, but not with the
 * secrets of an account someone removed: its key if it was the owner then, and its signer link.
 */
internal object ConfigCopies {
    private val OWNER = Regex("\"ownerNpub\"\\s*:\\s*\"([^\"]*)\"")
    private val OWNER_SECRETS = Regex("(\"(?:ownerHexKey|ownerNcryptsec)\"\\s*:\\s*)\"[^\"]*\"")
    private val KEY = Regex("\"ownerHexKey\"\\s*:\\s*\"([0-9a-fA-F]{64})\"")
    private val SIGNER_SECRETS = Regex("(\"(?:bunkerURI|secret|clientSecretKey)\"\\s*:\\s*)\"(?:[^\"\\\\]|\\\\.)*\"")

    /** Takes [npub]'s secrets out of every copy in [dir]. False when one could not be read or written again. */
    fun forget(dir: File, npub: String, hex: String, publicKeyOf: (String) -> String?): Boolean =
        dir.listFiles { f -> f.name.startsWith(CONFIG_SET_ASIDE) }.orEmpty().map { copy ->
            try {
                val text = copy.readText()
                val without = without(text, npub, hex, publicKeyOf)
                if (without != text) {
                    // Named like the rest, so a kill in between leaves a copy that is found again, never a stray one.
                    val next = File(dir, copy.name + ".tmp")
                    next.writeText(without)
                    if (!next.renameTo(copy)) error("could not replace it")
                }
                true
            } catch (_: Exception) {
                false
            }
        }.all { it }

    /** Only text is matched: the copy is there because it could not be parsed. */
    fun without(text: String, npub: String, hex: String, publicKeyOf: (String) -> String?): String {
        val names = setOf(npub, hex)
        val owner = OWNER.find(text)?.groupValues?.get(1)
        val key = KEY.find(text)?.groupValues?.get(1)
        val wasOwner = owner in names || (key != null && publicKeyOf(key).equals(hex, ignoreCase = true))
        var out = if (wasOwner) OWNER_SECRETS.replace(text) { it.groupValues[1] + "null" } else text
        for (name in names) {
            // Up to the end of its entry, or of a text that was cut off in it.
            val entry = Regex(Regex.escape("\"$name\"") + "\\s*:\\s*\\{[^}]*")
            out = entry.replace(out) { e -> SIGNER_SECRETS.replace(e.value) { it.groupValues[1] + "\"\"" } }
        }
        return out
    }
}
