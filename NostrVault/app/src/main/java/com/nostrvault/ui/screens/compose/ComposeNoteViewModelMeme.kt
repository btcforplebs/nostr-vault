package com.nostrvault.ui.screens

import android.net.Uri
import java.io.File

/**
 * A finished meme (PNG, or an animated GIF) from the Meme editor: attached like
 * a picked photo, so it uploads through the same media-server upload. iOS:
 * ComposeView.attachMeme.
 */
fun ComposeNoteViewModel.attachMeme(file: File, mimeType: String, caret: Int? = null) {
    if (_attachments.value.size >= MAX_ATTACHMENTS) {
        file.delete()
        return
    }
    attach(listOf(Attachment(uri = Uri.fromFile(file), mimeType = mimeType)), caret)
}
