package com.nostrvault.data.podcast

import com.nostrvault.service.NIP49Service
import com.nostrvault.ui.screens.settings.LockedKeyExport

/**
 * "Export show key" as a NIP-49 ncryptsec (Tron L5: the same password rule as [LockedKeyExport], with copy that says
 * a copy is sharing, [ShowKeyRules.EXPORT_CAPTION]). A finished export is remembered in [ShowKeyState]: it counts
 * toward [ShowKeyRules.Safety] and unlocks [ShowKeyStore.delete]. Apple twin `ShowKeyExport` in ShowKeyBackup.swift.
 */
object ShowKeyExport {
    sealed class Result {
        data class Locked(val ncryptsec: String) : Result()
        data class Password(val problem: String) : Result()
        data object NoKey : Result()
        data object Failed : Result()
    }

    /**
     * The ncryptsec, or why it can't be made. Only the active account's own shows export. [encrypt]: the bridge,
     * replaced in tests.
     */
    fun export(
        signer: ShowSigner,
        show: String,
        owner: String,
        password: String,
        confirm: String,
        encrypt: (String, String) -> String = NIP49Service::encrypt,
    ): Result {
        val problem = LockedKeyExport.passwordProblem(password, confirm)
        if (problem.isNotEmpty()) return Result.Password(problem)
        if (signer.activeOwner != owner.lowercase()) return Result.NoKey
        val sk = signer.secretHex(show, owner) ?: return Result.NoKey
        val locked = runCatching { encrypt(sk, password) }.getOrNull()?.takeIf { it.startsWith("ncryptsec1") }
            ?: return Result.Failed
        return Result.Locked(locked)
    }

    /** Called once the user copied or saved the ncryptsec. */
    fun markExported(signer: ShowSigner, show: String, owner: String) = signer.state.markExported(show, owner)
}
