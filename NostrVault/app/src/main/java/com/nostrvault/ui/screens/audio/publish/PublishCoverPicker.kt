package com.nostrvault.ui.screens.audio.publish

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.podcast.ShowPublishFlow
import com.nostrvault.ui.screens.music.Artwork
import com.nostrvault.ui.screens.podcasts.publish.PodcastPublishViewModel
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.launch

/**
 * Cover art for a show, episode or song: pick a photo, it's sent as a JPEG (location stripped) to the public servers,
 * and [url] gets the hosted link. A pasted https link works too. Apple twin `PublishCoverPicker.swift`.
 */
@Composable
fun PublishCoverPicker(url: String, onUrl: (String) -> Unit, model: PodcastPublishViewModel) {
    val scope = rememberCoroutineScope()
    var uploading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val pick = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        uploading = true
        error = null
        scope.launch {
            val hosted = model.uploadCover(uri)
            uploading = false
            if (hosted != null) onUrl(hosted) else error = "The cover didn't upload. Try again, or paste a link."
        }
    }
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Artwork(url.takeIf { ShowPublishFlow.isHttps(it) }, 72.dp)
            OutlinedButton(
                onClick = { pick.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) },
                enabled = !uploading,
            ) { Text(if (url.isEmpty()) "Choose cover" else "Change cover") }
            if (uploading) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
        }
        OutlinedTextField(
            value = url, onValueChange = onUrl, singleLine = true, modifier = Modifier.fillMaxWidth(),
            placeholder = { Text("or paste an https image link") },
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, autoCorrectEnabled = false),
        )
        error?.let { Text(it, color = SecondaryText, fontSize = 12.sp) }
    }
}
