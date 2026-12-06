package com.nostrvault.data.podcast

import android.util.Log
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.OwnMeshNpub
import com.nostrvault.relay.RelayForegroundService
import com.nostrvault.relay.desktopVaultsInEffect
import com.nostrvault.relay.vaultAuthRelayTag
import com.nostrvault.service.AmberSignerService
import com.nostrvault.service.NIP46Service
import com.nostrvault.service.NostrEvent
import com.nostrvault.service.NostrService
import com.nostrvault.service.VaultSocket
import com.nostrvault.service.resolveSecretKey
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Show key backup and restore (F4 design §2c, Tron M2/M3/L2).
 *
 * - Backup: kind 30078, `d` = `nv-show-key:<show>`, NIP-44 owner→owner (local key, Amber or the owner's bunker),
 *   signed by the owner, sent only to the owner's Vault `/private` relays: this phone's and each Desktop Vault
 *   reachable over HTTPS. Never to a public relay.
 * - Read-back: only a read-back from a Vault on another device makes the show safe to publish
 *   ([ShowKeyRules.Safety]); a pairing doesn't.
 * - Restore: never deletes or overwrites a backup. A key the owner's 10064/10164 doesn't list is kept and reported.
 *
 * Apple twin `ShowKeyBackup.swift`; the payload JSON is the same on both.
 */
@Singleton
class ShowKeyBackup @Inject constructor(
    private val configStore: ConfigStore,
    private val nostrService: NostrService,
    private val amberSignerService: AmberSignerService,
    private val showSigner: ShowSigner,
) {
    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }
    private val state get() = showSigner.state

    sealed class BackupError(message: String) : Exception(message) {
        class NoKey : BackupError("no key for this show")
        class AccountChanged : BackupError("the account changed")
        class NoVault : BackupError("this phone's Vault isn't running")
        class EncryptFailed : BackupError("couldn't encrypt the key")
        class SignFailed : BackupError("couldn't sign with this account")
    }

    // ── Backup ──

    /**
     * Writes the backup and reads it back from every other Vault it went to. The publish log in it is the union of
     * this phone's and every earlier backup's (the 30078 is replaceable, so writing only ours would wipe the other
     * devices' ids). A read-back is recorded in [ShowKeyState], which unlocks publishing.
     */
    suspend fun backup(show: String, title: String, owner: String): ShowKeyRules.Safety {
        val s = show.lowercase()
        val o = owner.lowercase()
        if (showSigner.activeOwner != o) throw BackupError.AccountChanged()
        val sk = showSigner.secretHex(s, o) ?: throw BackupError.NoKey()
        val nsec = HavenBridge.encodeNsec(sk) ?: throw BackupError.NoKey()
        val local = localPrivateURL()
        val vaults = otherVaults()
        for (earlier in earlierPayloads(s, o, local, vaults)) {
            state.merge(s, ShowPublishLog(earlier.signed.orEmpty().map(String::lowercase)))
            state.markOwned(s, earlier.createdAt)
        }
        val payload = ShowKeyRules.BackupPayload(
            nsec = nsec,
            title = title,
            createdAt = state.ownedSince(s) ?: (System.currentTimeMillis() / 1000),
            signed = state.log(s).ids,
        )
        val plain = json.encodeToString(ShowKeyRules.BackupPayload.serializer(), payload)
        if (showSigner.activeOwner != o) throw BackupError.AccountChanged()
        val sealed = encryptToSelf(plain, o) ?: throw BackupError.EncryptFailed()
        // Never publish anything that isn't ciphertext.
        if (sealed.isEmpty() || sealed.lowercase().contains("nsec1") || sealed.contains("\"nsec\"")) throw BackupError.EncryptFailed()
        // The read-back proves the event is stored, not that it opens: check it does, so a signer that encrypted
        // with another key can't make the show count as safe (Tron L1 on #3141).
        if (decryptFromSelf(sealed, o) != plain) throw BackupError.EncryptFailed()
        val event = signBackup(sealed, ShowKeyRules.backupDTag(s), o) ?: throw BackupError.SignFailed()

        if (local != null) VaultSocket.publish(local, event, { signAuth(local, it) }, timeoutMs = 8_000)
        var safety = ShowKeyRules.Safety(exported = state.exported(s, o), canReadBack = vaults.isNotEmpty())
        for (vault in vaults) {
            val url = vault.base.trimEnd('/') + PRIVATE_PATH
            if (!VaultSocket.publish(url, event, { signAuth(url, it) }, timeoutMs = 8_000)) continue
            val back = VaultSocket.query(url, filter(o, s), { signAuth(url, it) }, timeoutMs = 8_000)
            if (back?.any { it.id == event.id } == true) safety = safety.copy(readBackFrom = safety.readBackFrom + vault.name)
        }
        state.record(safety, s, o)
        return safety
    }

    /** Whether a read-back is possible at all: an HTTPS Desktop Vault that isn't this phone. */
    val canReadBack: Boolean get() = otherVaults().isNotEmpty()

    /**
     * The owner's Desktop Vaults on other devices reachable over HTTPS, as `wss://` bases. Mesh-only Vaults aren't
     * reachable this way yet, so they don't count toward [ShowKeyRules.Safety] (export instead).
     */
    fun otherVaults(): List<ShowKeyRules.ReadBackVault> {
        val config = configStore.config.value
        val candidates = config.desktopVaultsInEffect.map {
            ShowKeyRules.VaultCandidate(name = it.name, httpsURL = it.httpsURL, meshNpub = it.meshNpub)
        }
        return ShowKeyRules.readBackVaults(candidates, OwnMeshNpub.value, listOf(config.relayURL))
    }

    /** Earlier backups of this show: decrypted, the owner's, and holding this show's key. Read only to merge logs. */
    private suspend fun earlierPayloads(
        show: String,
        owner: String,
        local: String?,
        vaults: List<ShowKeyRules.ReadBackVault>,
    ): List<ShowKeyRules.BackupPayload> {
        val events = ArrayList<NostrEvent>()
        if (local != null) events += VaultSocket.query(local, filter(owner, show), { signAuth(local, it) }).orEmpty()
        for (vault in vaults) {
            val url = vault.base.trimEnd('/') + PRIVATE_PATH
            events += VaultSocket.query(url, filter(owner, show), { signAuth(url, it) }, timeoutMs = 8_000).orEmpty()
        }
        val seen = HashSet<String>()
        return events.filter { seen.add(it.id) && it.pubkey.lowercase() == owner && dTag(it) == ShowKeyRules.backupDTag(show) }
            .mapNotNull { e -> payload(e, owner)?.takeIf { keyPubkey(it) == show } }
    }

    // ── Restore ──

    data class Restored(val show: String, val title: String, val verdict: ShowKeyRules.RestoreVerdict)

    /**
     * Every show key backup on this phone's Vault, checked and, when the key is the owner's and matches its `d` tag,
     * saved. `NotInList` keys are saved too (they are real) and reported so the user can add them back or ignore
     * them. Nothing is ever deleted.
     */
    suspend fun restore(owner: String): List<Restored> {
        val o = owner.lowercase()
        if (showSigner.activeOwner != o) return emptyList()
        // This phone's /private, and every HTTPS Desktop Vault's: on a new phone (the lost-phone case M2 is for)
        // this phone's /private is empty until pairing fills it, while the Desktop Vault already has the backup.
        val fields = "\"kinds\":[${ShowKeyRules.BACKUP_KIND}],\"authors\":[\"$o\"]"
        val events = ArrayList<NostrEvent>()
        localPrivateURL()?.let { local -> events += VaultSocket.queryAll(local, fields, { signAuth(local, it) }).orEmpty() }
        for (vault in otherVaults()) {
            val url = vault.base.trimEnd('/') + PRIVATE_PATH
            events += VaultSocket.queryAll(url, fields, { signAuth(url, it) }, timeoutMs = 8_000).orEmpty()
        }
        val seen = HashSet<String>()
        val groups = ShowKeyRules.newestFirstPerDTag(
            events.filter { seen.add(it.id) && dTag(it)?.startsWith(ShowKeyRules.BACKUP_PREFIX) == true },
        ) { dTag(it).orEmpty() to it.createdAt }
        if (groups.isEmpty()) return emptyList()
        val listed = ownerListShows(o)
        return groups.map { copies ->
            // Newest first, keep the first copy that opens and holds its show's key (Tron on #3141): one corrupt or
            // stale copy on one Vault must not hide an older good one.
            var e = copies.first()
            var payload: ShowKeyRules.BackupPayload? = null
            for (copy in copies) {
                if (copy.pubkey.lowercase() != o) continue
                val p = payload(copy, o) ?: continue
                if (keyPubkey(p) != ShowKeyRules.show(fromDTag = dTag(copy).orEmpty())) continue
                e = copy
                payload = p
                break
            }
            val d = dTag(e).orEmpty()
            val verdict = ShowKeyRules.restoreVerdict(e.pubkey, o, d, payload?.let(::keyPubkey), listed)
            val show = ShowKeyRules.show(fromDTag = d).orEmpty()
            if (verdict is ShowKeyRules.RestoreVerdict.Refused) {
                Log.w(TAG, "a backup was refused")
            } else if (payload != null) {
                val sk = HavenBridge.decodeNsec(payload.nsec)
                if (sk != null && ShowKeyStore.save(sk, show, o) == ShowKeyStore.SaveResult.Conflict) {
                    Log.w(TAG, "a different key is already held for a show; kept it")
                }
                state.markOwned(show, payload.createdAt)
                state.merge(show, ShowPublishLog(payload.signed.orEmpty().map(String::lowercase)))
            }
            Restored(show, payload?.title.orEmpty(), verdict)
        }
    }

    /** Shows in the owner's newest 10064/10164 (read relays + the owner's write relays), null when none answered. */
    private suspend fun ownerListShows(owner: String): Set<String>? {
        val config = configStore.config.value
        val relays = (config.readRelays + nostrService.outboxRelays.value[owner].orEmpty()).distinct()
        if (relays.isEmpty()) return null
        val filter = PodcastDiscovery.filter(PodcastHostClaims.OWNER_LIST_KINDS, authors = listOf(owner), limit = 4)
        val raw = runCatching { nostrService.queryRawEvents(listOf(filter), relays, timeoutMs = 8_000) }.getOrNull()
            ?: return null
        val lists = raw.filter { HavenBridge.verifyEvent(it.toString()) }.mapNotNull(PodcastDiscovery::event)
        if (lists.isEmpty()) return null
        return PodcastHostClaims.listedShows(PodcastHostClaims.ownerLists(lists)[owner])
    }

    // ── Pieces ──

    private suspend fun payload(e: NostrEvent, owner: String): ShowKeyRules.BackupPayload? =
        decryptFromSelf(e.content, owner)?.let { plain ->
            runCatching { json.decodeFromString(ShowKeyRules.BackupPayload.serializer(), plain) }.getOrNull()
        }

    private fun keyPubkey(p: ShowKeyRules.BackupPayload): String? =
        HavenBridge.decodeNsec(p.nsec)?.let(ShowSigner::derivedPubkey)

    private fun dTag(e: NostrEvent): String? = e.tags.firstOrNull { it.size >= 2 && it[0] == "d" }?.get(1)

    private fun filter(owner: String, show: String) =
        "{\"kinds\":[${ShowKeyRules.BACKUP_KIND}],\"authors\":[\"$owner\"],\"#d\":[\"${ShowKeyRules.backupDTag(show)}\"]}"

    /** This phone's Vault `/private`; null with an outside relay (no /private there) or a relay not running. */
    private fun localPrivateURL(): String? {
        val config = configStore.config.value
        if (config.useExternalRelay || !RelayForegroundService.readyForConnections.value) return null
        return config.localRelayURL("private")
    }

    /** `/private` asks for NIP-42 AUTH by the owner. Another Vault's URL is its own relay tag. */
    private suspend fun signAuth(url: String, challenge: String): NostrEvent? = runCatching {
        nostrService.signEventAsync(
            kind = 22242,
            content = "",
            tags = listOf(listOf("relay", configStore.config.value.vaultAuthRelayTag(url)), listOf("challenge", challenge)),
            forceOwner = true,
        )
    }.getOrNull()

    private suspend fun signBackup(content: String, d: String, owner: String): NostrEvent? = try {
        val lock = nostrService.lockPostingAccount()
        if (lock.hex.lowercase() != owner) null
        // A literal kind: UserListSignGuardTest flags a signer whose kind is a variable.
        else nostrService.signEventAsync(kind = 30078, content = content, tags = listOf(listOf("d", d)), lockedTo = lock)
            ?.takeIf { it.pubkey.lowercase() == owner }
            ?.also { nostrService.requireStillPostingAs(lock, it.pubkey) }
    } catch (e: CancellationException) {
        throw e
    } catch (_: Exception) {
        null
    }

    // NIP-44 to self: local key, Amber, or the account's bunker (as PrivateCopyService).

    private suspend fun encryptToSelf(plaintext: String, me: String): String? = try {
        when (configStore.config.value.activeSigningMode()) {
            "amber" -> amberSignerService.nip44Encrypt(plaintext, me)
            "nip46" -> if (bunkerReady(me)) NIP46Service.nip44Encrypt(me, plaintext) else null
            else -> nostrService.resolveSecretKey(forceOwner = false)?.let { sk ->
                withContext(Dispatchers.Default) { HavenBridge.encryptNIP44(plaintext, me, sk) }
            }
        }
    } catch (e: CancellationException) {
        throw e
    } catch (_: Exception) {
        null
    }

    private suspend fun decryptFromSelf(ciphertext: String, me: String): String? = try {
        when (configStore.config.value.activeSigningMode()) {
            "amber" -> amberSignerService.nip44Decrypt(ciphertext, me)
            "nip46" -> if (bunkerReady(me)) NIP46Service.nip44Decrypt(me, ciphertext) else null
            else -> nostrService.resolveSecretKey(forceOwner = false)?.let { sk ->
                withContext(Dispatchers.Default) { HavenBridge.decryptNIP44(ciphertext, me, sk) }
            }
        }
    } catch (e: CancellationException) {
        throw e
    } catch (_: Exception) {
        null
    }

    private suspend fun bunkerReady(me: String): Boolean {
        if (NIP46Service.isConnected.value && NIP46Service.connectedPubkey == me) return true
        val config = configStore.config.value
        val bunker = config.bunkerConfig(config.activeOrOwnerNpub()) ?: return false
        return NIP46Service.connectForAccount(bunker, me) != null
    }

    companion object {
        private const val TAG = "ShowKeyBackup"
        private const val PRIVATE_PATH = "/private"
    }
}
