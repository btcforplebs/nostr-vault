package com.nostrvault.data.podcast

import kotlinx.serialization.Serializable

/**
 * The rules every per-show key follows (NIP-F4: each podcast is its own keypair). Pure, so JVM tests pin them; the
 * cases match Apple `ShowKeyRules.swift` (MediaLogicTests ShowKeyTests). Design:
 * RESEARCH/NV_AUDIO_HOSTING_F4_2026_12_05.md §2, Tron's review §7.
 */
object ShowKeyRules {
    // ── What a show key may sign (§2b, Tron L1) ──

    /**
     * Profile, deletion of its own events, episodes, relay list, Blossom server list, show metadata. Never 24242
     * (uploads are signed by the owner), never notes, DMs, reactions, zaps, comments or wallet kinds.
     */
    val ALLOWED_KINDS: Set<Int> = setOf(0, 5, 54, 10002, 10063, 10154)

    /** What a show key's kind 5 may name. */
    val DELETABLE_KINDS: Set<Int> = setOf(54, 10154)

    /**
     * What a show can't publish until its key is safe (Tron M2): profile, episodes, show metadata. Ep 1 must not go
     * out while the key is on one device only.
     */
    val NEEDS_SAFE_KINDS: Set<Int> = setOf(0, 54, 10154)

    const val UNSAFE_REFUSAL = "this show's key is only on this device; keep a copy before the show goes out"

    /**
     * Why the show key must not sign this, or null when it may. [signedIds]: event ids this show key signed on this
     * account's devices. [safe]: the key is known to exist off this device ([Safety.canPublish]).
     */
    fun refusal(
        kind: Int,
        tags: List<List<String>>,
        show: String,
        owner: String,
        signedIds: Set<String>,
        safe: Boolean,
    ): String? {
        val s = show.lowercase()
        val o = owner.lowercase()
        if (s == o) return "the show key is the owner key"
        if (kind !in ALLOWED_KINDS) return "kind $kind is not a show kind"
        if (kind in NEEDS_SAFE_KINDS && !safe) return UNSAFE_REFUSAL
        if (kind != 5) return null
        var named = 0
        for (t in tags) {
            if (t.size < 2) continue
            when (t[0]) {
                "e" -> {
                    if (t[1].lowercase() !in signedIds) return "deletion names an event this show didn't sign"
                    named++
                }
                "a" -> {
                    val parts = t[1].split(":")
                    val k = parts.getOrNull(0)?.toIntOrNull()
                    if (parts.size < 2 || k == null || k !in DELETABLE_KINDS || parts[1].lowercase() != s) {
                        return "deletion names an address that isn't this show's"
                    }
                    named++
                }
                "k" -> {
                    val k = t[1].toIntOrNull()
                    if (k == null || k !in DELETABLE_KINDS) return "deletion names kind ${t[1]}"
                }
            }
        }
        return if (named == 0) "deletion names nothing" else null
    }

    // ── Credential store entry (Tron S3 on #3091) ──

    /** Prefix of every show key entry in `nostrvault_credentials`. */
    const val STORE_PREFIX = "show-key-"

    /**
     * A show key is filed under its owner: `show-key-<owner>:<show>`, both hex. Only the owner's own shows are
     * listed, signed or backed up, so the next account on a phone can't see or sign as the last account's shows.
     */
    fun storeAccount(owner: String, show: String): String = STORE_PREFIX + owner.lowercase() + ":" + show.lowercase()

    /** The show pubkey of a store entry when it is [owner]'s, else null. */
    fun show(fromAccount: String, owner: String): String? {
        if (!fromAccount.startsWith(STORE_PREFIX)) return null
        val parts = fromAccount.removePrefix(STORE_PREFIX).lowercase().split(":")
        val o = owner.lowercase()
        if (parts.size != 2 || parts[0] != o || !isHexKey(o) || !isHexKey(parts[1])) return null
        return parts[1]
    }

    /**
     * The credential entries Factory Reset's wipe removes: everything except show keys (Tron S6). Pure, so the
     * data-loss guard is tested (Tron L3 on #3141).
     */
    fun wipedByFactoryReset(entries: Collection<String>): List<String> = entries.filterNot { it.startsWith(STORE_PREFIX) }

    // ── Backup (§2c, Tron L2/M3) ──

    /** NIP-78 app data, owner-signed, NIP-44 owner→owner, on the owner's Vault `/private` relays only. */
    const val BACKUP_KIND = 30078
    const val BACKUP_PREFIX = "nv-show-key:"

    fun backupDTag(show: String): String = BACKUP_PREFIX + show.lowercase()

    /** Every copy per `d` tag, newest first, one list per tag. [key]: (d, created_at). */
    fun <T> newestFirstPerDTag(events: List<T>, key: (T) -> Pair<String, Long>): List<List<T>> =
        events.groupBy { key(it).first }.values.map { group -> group.sortedByDescending { key(it).second } }

    /** One event per `d` tag, the newest (the same backup can come back from several Vaults). [key]: (d, created_at). */
    fun <T> newestPerDTag(events: List<T>, key: (T) -> Pair<String, Long>): List<T> =
        events.groupBy { key(it).first }.values.map { group -> group.maxBy { key(it).second } }

    /** The show pubkey a backup's `d` tag names, or null when it isn't one. */
    fun show(fromDTag: String): String? {
        if (!fromDTag.startsWith(BACKUP_PREFIX)) return null
        return fromDTag.removePrefix(BACKUP_PREFIX).lowercase().takeIf(::isHexKey)
    }

    /**
     * What the encrypted content holds; the same JSON as Apple's (`created_at`, bech32 `nsec`), so a key backed up
     * on one platform restores on the other. [signed]: event ids the show key signed on this account's devices (the
     * theft alarm's log), so every device knows them.
     */
    @Serializable
    data class BackupPayload(
        val nsec: String,
        val title: String,
        @kotlinx.serialization.SerialName("created_at") val createdAt: Long,
        val signed: List<String>? = null,
    )

    /** Export copy (Tron L5): a copy is sharing, not a hand-over. */
    const val EXPORT_CAPTION = "This show's key, locked with your password (NIP-49 ncryptsec). Whoever has it and the " +
        "password can post as the show. Giving a copy to a co-host shares the show: your copy keeps working. Nostr " +
        "can't take a key back."

    sealed class RestoreVerdict {
        /** Use it. */
        data object Ok : RestoreVerdict()

        /**
         * A real backup, but the owner's 10064/10164 doesn't list the show (a failed list write, or another app
         * wrote the list). Kept, never deleted; the user picks "add back" or "ignore" (Tron M3).
         */
        data object NotInList : RestoreVerdict()

        /** Not the owner's, or the key isn't the show the `d` tag names. Reported and not used; never deleted. */
        data class Refused(val why: String) : RestoreVerdict()
    }

    /**
     * [derivedPubkey]: the pubkey of the decrypted key (null: unreadable). [ownerListShows]: shows in the owner's
     * newest 10064/10164, null when the list couldn't be read.
     */
    fun restoreVerdict(
        eventAuthor: String,
        owner: String,
        dTag: String,
        derivedPubkey: String?,
        ownerListShows: Set<String>?,
    ): RestoreVerdict {
        if (eventAuthor.lowercase() != owner.lowercase()) return RestoreVerdict.Refused("not written by this account")
        val show = show(fromDTag = dTag) ?: return RestoreVerdict.Refused("not a show key backup")
        val derived = derivedPubkey?.lowercase() ?: return RestoreVerdict.Refused("can't be read")
        if (derived != show) return RestoreVerdict.Refused("the key isn't the show it names")
        if (ownerListShows == null || show !in ownerListShows) return RestoreVerdict.NotInList
        return RestoreVerdict.Ok
    }

    // ── Before the first publish (Tron M2) ──

    /**
     * A show goes public only once its key exists somewhere other than this device: read back from a Vault on
     * another device, or exported as an ncryptsec. Pairings don't count, only read-backs.
     */
    data class Safety(
        /** Names of other-device Vaults the backup was read back from. */
        val readBackFrom: List<String> = emptyList(),
        val exported: Boolean = false,
        /**
         * A Desktop Vault this phone can reach over HTTPS exists. Without one (mesh-only, or none) a read-back can't
         * happen yet, so the line steers to export only.
         */
        val canReadBack: Boolean = true,
    ) {
        val canPublish: Boolean get() = readBackFrom.isNotEmpty() || exported

        val line: String
            get() = when {
                readBackFrom.isNotEmpty() ->
                    "This show's key is saved on ${readBackFrom.joinToString(", ")}" + if (exported) " and in an export." else "."
                exported -> "This show's key is only on this device and in your export. Keep the export safe."
                canReadBack -> "This show's key is only on this device. Before the show goes out, keep a copy: export it, or save it to a Desktop Vault."
                else -> "This show's key is only on this device. Before the show goes out, export it and keep the export safe."
            }
    }

    // ── Where a read-back may come from (Tron M2 on #3091) ──

    data class VaultCandidate(
        val name: String,
        /** `https://host[:port]`, null for a mesh-only Vault. */
        val httpsURL: String?,
        /** Mesh npub, null without one. */
        val meshNpub: String?,
    )

    data class ReadBackVault(val name: String, val base: String)

    /**
     * The Vaults a backup read-back counts from: HTTPS only, and never this device itself, by mesh npub or by host
     * ([ownHosts]: this device's relay domain(s)). A read-back from this device is one copy, not two.
     */
    fun readBackVaults(vaults: List<VaultCandidate>, ownMeshNpub: String?, ownHosts: List<String>): List<ReadBackVault> {
        val own = ownHosts.mapNotNull(::hostKey).toSet()
        val ownNpub = ownMeshNpub?.lowercase()
        return vaults.mapNotNull { v ->
            val https = v.httpsURL ?: return@mapNotNull null
            if (!https.lowercase().startsWith("https://")) return@mapNotNull null
            val host = hostKey(https) ?: return@mapNotNull null
            if (host in own) return@mapNotNull null
            if (ownNpub != null && v.meshNpub?.lowercase() == ownNpub) return@mapNotNull null
            ReadBackVault(v.name.ifEmpty { host }, "wss://" + https.drop("https://".length))
        }
    }

    /** `host[:port]`, lowercased, without scheme, path or trailing dot. */
    fun hostKey(url: String): String? {
        var s = url.trim().lowercase()
        for (scheme in listOf("wss://", "ws://", "https://", "http://")) {
            if (s.startsWith(scheme)) { s = s.removePrefix(scheme); break }
        }
        s = s.substringBefore('/').trimEnd('.')
        return s.ifEmpty { null }
    }

    fun isHexKey(s: String): Boolean = s.length == 64 && s.all { it in '0'..'9' || it in 'a'..'f' }
}
