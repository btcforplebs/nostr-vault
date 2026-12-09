package com.nostrvault.ui.screens.dm

import android.net.Uri
import java.io.File
import com.nostrvault.ui.screens.groups.GroupMediaSender

/**
 * How one tray item of a NIP-17 DM goes out (DMMultiSend), now that the DM + menu (ChatAttachMenu,
 * #3338) also offers "From your Vault". Pure, for tests. Apple twin: DMMediaSender.sendLocked.
 * - A picked photo or video: locked as a kind 15 ([Step.Lock]).
 * - A Vault item on a server others can reach: its link, as a message of its own ([Step.Link]).
 * - A Vault item only on this device (its link is this phone's relay, which nobody else can reach):
 *   locked from the copy here, so a private photo never lands on a public server ([Step.LockFile]).
 * - A Vault item on a desktop Vault only you can reach (LAN, Tailscale, `.local`, `.fips`): read from there and
 *   locked the same way ([Step.FetchLock]); its link never goes out ([GroupMediaSender.onlyYouCanOpen]).
 */
internal object DMVaultSend {
    sealed interface Step {
        /** A picked photo or video, locked from what the picker gave. */
        data class Lock(val uri: Uri) : Step
        /** A Vault item only on this phone, locked from its copy here; [video] from the item's type. */
        data class LockFile(val file: File, val video: Boolean) : Step
        data class Link(val url: String) : Step
        /** A Vault item only on a desktop Vault on your network (Tron G1): read from there, then locked like [LockFile]. */
        data class FetchLock(val url: String, val sha256: String, val video: Boolean) : Step
    }

    const val DEVICE_ONLY_MISSING = "That one is only on this device and its copy here is gone."

    fun plan(item: GroupMediaSender.Item): Step = when (item) {
        is GroupMediaSender.Item.Picked -> Step.Lock(item.uri)
        is GroupMediaSender.Item.Hosted -> {
            val vault = item.item
            val video = DMVideo.isVideoMime(GroupMediaSender.hostedMime(vault))
            when (val source = runCatching { GroupMediaSender.source(vault) }.getOrElse { throw IllegalStateException(DEVICE_ONLY_MISSING) }) {
                GroupMediaSender.Source.Link -> Step.Link(GroupMediaSender.hosted(vault).url)
                is GroupMediaSender.Source.Copy -> Step.LockFile(source.file, video)
                is GroupMediaSender.Source.Fetch -> Step.FetchLock(source.url, vault.sha256, video)
            }
        }
    }

    /** Milliseconds to wait before signing a message that must be dated [stampSec] or later. */
    fun waitMs(nowMs: Long, stampSec: Long): Long = maxOf(0L, stampSec * 1000 - nowMs)
}
