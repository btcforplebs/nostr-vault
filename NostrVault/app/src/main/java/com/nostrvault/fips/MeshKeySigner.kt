package com.nostrvault.fips

import android.util.Base64
import com.nostrvault.data.local.CredentialStore
import com.nostrvault.relay.HavenBridge
import com.nostrvault.service.EventPublisher
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonPrimitive

/**
 * Signs with this device's own mesh key (the engine's, made by [FipsMeshManager]), never the owner's: the copy start
 * and Blossom over the mesh ([MeshKeyAuth]). With [MeshPairingHello] (kind 21195) the only readers of the mesh nsec
 * outside the engine (Tron T2): read per call, never logged, never kept, and only the kinds in [KINDS] are signed, so
 * this is no general signing function. A missing key is the engine's to make, so nothing is signed. Twin of Apple's
 * `MeshKeySigner.swift` (#1803).
 */
object MeshKeySigner {
    /** The copy start (27235) and Blossom over the mesh (24242): nothing else is signed here. */
    val KINDS = setOf(MeshKeyAuth.START_KIND, MeshKeyAuth.BLOSSOM_KIND)

    /** Swapped in the tests: the mesh nsec, or null when the engine has not made one. */
    internal var readNsec: () -> String? = { runCatching { CredentialStore.readMeshNsec() }.getOrNull() }

    /**
     * A signed event as the base64 an `Authorization: Nostr` header carries (the engine adds "Nostr " for the start),
     * or null when this device has no mesh key, [kind] is not one this signs, or signing failed.
     */
    fun authorization(kind: Int, content: String, tags: List<List<String>>): String? {
        if (kind !in KINDS) return null
        val signed = withKey { sec, pub ->
            val unsigned = EventPublisher.buildUnsignedEvent(pub, kind, content, tags)
            EventPublisher.signWithGoBackend(unsigned, sec)?.takeIf { signedBy(it, pub, kind) }
        } ?: return null
        return Base64.encodeToString(signed.toByteArray(), Base64.NO_WRAP)
    }

    /**
     * A Blossom token over the mesh for [receivers] ([MeshKeyAuth.blossomTags]), or null with no mesh key. [content]
     * gets a random word: a vault takes each token id once, so two for the same blob signed in the same second must
     * differ.
     */
    fun blossom(
        verb: MeshKeyAuth.Verb,
        sha256s: List<String>,
        receivers: List<String>,
        content: String,
        lifetimeS: Long = MeshKeyAuth.BLOSSOM_LIFETIME_S,
        size: Long? = null,
    ): String? {
        val tags = MeshKeyAuth.blossomTags(verb, sha256s, receivers, lifetimeS = lifetimeS, size = size) ?: return null
        return authorization(MeshKeyAuth.BLOSSOM_KIND, "$content ${java.util.UUID.randomUUID().toString().take(8)}", tags)
    }

    /**
     * A publish token for [receiver] ([MeshKeyAuth.publishTags]): the vault sends what this connection hands it. Null
     * with no mesh key. A random word in the content: the vault takes each token id once.
     */
    fun publish(receiver: String): String? {
        val tags = MeshKeyAuth.publishTags(receiver) ?: return null
        return authorization(MeshKeyAuth.BLOSSOM_KIND, "Publish ${java.util.UUID.randomUUID().toString().take(8)}", tags)
    }

    /**
     * A `/files` event signed with this device's mesh key, as the JSON the relay takes, or null (no mesh key, or not a
     * `/files` event: [fileNotesAllowed]). The file note (1063), its deletion (5) and the room's AUTH (22242); the
     * vault refuses the account key for all three (haven-go files_relay.go), so nothing else may sign them.
     */
    fun fileNotes(kind: Int, tags: List<List<String>>, content: String = ""): String? {
        if (!fileNotesAllowed(kind, tags)) return null
        return withKey { sec, pub ->
            val unsigned = EventPublisher.buildUnsignedEvent(pub, kind, content, tags)
            EventPublisher.signWithGoBackend(unsigned, sec)?.takeIf { signedBy(it, pub, kind) }
        }
    }

    /**
     * Only `/files` events: a 1063, a kind 5 that says `k` 1063, an AUTH whose relay is a `/files` room. Kept narrow
     * so this is still no general signing function (Tron T2): a mesh-key kind 5 for a note is fine, one for a post is
     * not.
     */
    internal fun fileNotesAllowed(kind: Int, tags: List<List<String>>): Boolean = when (kind) {
        FileNote.KIND -> true
        FileNote.DELETION_KIND -> tags.any { it.size >= 2 && it[0] == "k" && it[1] == FileNote.KIND.toString() } &&
            tags.none { it.size >= 2 && it[0] == "k" && it[1] != FileNote.KIND.toString() }
        FileNote.AUTH_KIND -> tags.any { it.size >= 2 && it[0] == "relay" && it[1].substringBefore('?').trimEnd('/').endsWith("/files") }
        else -> false
    }

    /**
     * This device's FIPS Node binding to [node] ([FipsNodeBinding]): kind 30078 with exactly the d and node tags, as
     * the JSON the relays take, or null with no mesh key. Kept to that one shape so this stays no general signing
     * function (Tron T2); the mesh key signs it, never the account key.
     */
    fun nodeBinding(node: String): String? {
        if (!node.startsWith("npub1")) return null
        return withKey { sec, pub ->
            if (HavenBridge.encodeNpub(pub) == node) return@withKey null
            val unsigned = EventPublisher.buildUnsignedEvent(pub, FipsNodeBinding.KIND, "", FipsNodeBinding.tags(node))
            EventPublisher.signWithGoBackend(unsigned, sec)?.takeIf { signedBy(it, pub, FipsNodeBinding.KIND) }
        }
    }

    /** This device's mesh npub from its key, read only: null when the engine has not made one yet (never makes one). */
    fun npub(): String? = withKey { _, pub -> HavenBridge.encodeNpub(pub) }

    /** The mesh key for one call: read, used, dropped. Never logged (Tron T2). */
    internal fun <T> withKey(block: (secretHex: String, pubkeyHex: String) -> T?): T? {
        val nsec = readNsec() ?: return null
        val sec = HavenBridge.decodeNsec(nsec) ?: return null
        val pub = runCatching { HavenBridge.getPublicKey(sec) }.getOrNull()?.lowercase() ?: return null
        return block(sec, pub)
    }

    /** The signed event is the one asked for: this key, this kind. */
    internal fun signedBy(signedJson: String, pubkeyHex: String, kind: Int): Boolean = runCatching {
        val o = Json.parseToJsonElement(signedJson) as JsonObject
        o["pubkey"]?.jsonPrimitive?.content.equals(pubkeyHex, ignoreCase = true) && o["kind"]?.jsonPrimitive?.int == kind
    }.getOrDefault(false)
}
