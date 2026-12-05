package com.nostrvault.ui.screens

import androidx.compose.runtime.Stable
import com.nostrvault.service.BlossomBackupSummary

/**
 * A grid tile's or list row's Blossom backup answer and the actions on it.
 * The tiles no longer ask the servers (that was a GET per server per tile),
 * so [summary] is only known once the photo screen or an action has asked.
 *
 * Each pass builds a new one per tile, so it compares by its answer, not its
 * identity (V-D15): an unchanged tile is skipped. The actions are left out of
 * the comparison: they are fresh lambdas every pass, and act on the tile's
 * item, which the row compares on its own.
 */
@Stable
internal class BackupBadgeState(
    /** Null until every configured server has answered once. */
    val summary: BlossomBackupSummary?,
    val mirrorCount: Int,
    /** The file is on this phone, so it can be uploaded. */
    val isLocal: Boolean,
    val busy: Boolean,
    val onMirror: () -> Unit,
    val onSaveToVault: () -> Unit,
) {
    /**
     * The menu's Mirror to Blossom: also offered while no server has been
     * asked yet, since the upload asks the servers first. iOS `mayNeedMirror`.
     */
    val mayNeedMirror: Boolean get() = mayNeedMirror(isLocal, mirrorCount, summary)

    override fun equals(other: Any?): Boolean =
        other is BackupBadgeState && summary == other.summary && mirrorCount == other.mirrorCount &&
            isLocal == other.isLocal && busy == other.busy

    override fun hashCode(): Int = (((summary?.hashCode() ?: 0) * 31 + mirrorCount) * 31 + isLocal.hashCode()) * 31 + busy.hashCode()

    companion object {
        fun mayNeedMirror(isLocal: Boolean, mirrorCount: Int, summary: BlossomBackupSummary?): Boolean =
            isLocal && mirrorCount > 0 && (summary?.needsMirror ?: true)
    }
}
