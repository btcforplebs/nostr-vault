package com.nostrvault.service.calls

import android.Manifest

/**
 * What a call asks for at run time (NIP-AC "Platform Integration"): the microphone, and the camera
 * for a video call. Asked when you tap Call or Accept, never before.
 */
object CallPermissions {
    fun needed(type: CallType): List<String> = buildList {
        add(Manifest.permission.RECORD_AUDIO)
        if (type == CallType.VIDEO) add(Manifest.permission.CAMERA)
    }

    /** A video call can go on as voice without the camera; without the microphone there is no call. */
    fun canCall(granted: (String) -> Boolean): Boolean = granted(Manifest.permission.RECORD_AUDIO)

    const val NO_MIC = "Calls need the microphone. Allow it in Settings › Apps › Nostr Vault › Permissions."
}
