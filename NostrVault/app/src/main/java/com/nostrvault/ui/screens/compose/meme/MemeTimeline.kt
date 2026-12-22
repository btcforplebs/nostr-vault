package com.nostrvault.ui.screens.compose.meme

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.RangeSlider
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.SecondaryText
import java.util.Locale

/**
 * A GIF meme's timeline: play/pause and a scrubber for the frame shown, and,
 * for the selected text box, the show-from / show-to range of when its text
 * is on the GIF.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MemeTimeline(
    gif: GifFrames,
    timeMs: Int,
    playing: Boolean,
    accent: Color,
    onPlayToggle: () -> Unit,
    onSeek: (Int) -> Unit,
    selected: MemeTextBox?,
    onRange: (Float, Float) -> Unit,
) {
    val total = gif.durationMs.coerceAtLeast(1)
    val sliderColors = SliderDefaults.colors(thumbColor = accent, activeTrackColor = accent)
    Column(Modifier.fillMaxWidth()) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = onPlayToggle) {
                Icon(if (playing) Icons.Filled.Pause else Icons.Filled.PlayArrow, if (playing) "Pause" else "Play", tint = accent)
            }
            Slider(
                value = timeMs.toFloat().coerceIn(0f, total.toFloat()),
                onValueChange = { onSeek(it.toInt()) },
                valueRange = 0f..total.toFloat(),
                colors = sliderColors,
                modifier = Modifier.weight(1f).semantics { contentDescription = "GIF position" },
            )
            Spacer(Modifier.width(8.dp))
            Text("${secs(timeMs)} / ${secs(total)}", fontSize = 12.sp, color = SecondaryText)
        }
        if (selected != null) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    "Text shows ${secs((selected.showFrom * total).toInt())} to ${secs((selected.showTo * total).toInt())}",
                    fontSize = 13.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f),
                )
                // The start of the frame on screen, so that frame is inside the range.
                val here = gif.startOf(gif.frameAt(timeMs)).toFloat() / total
                TextButton(onClick = { onRange(here, selected.showTo) }) { Text("From here", fontSize = 13.sp) }
                TextButton(onClick = { onRange(selected.showFrom, here) }) { Text("To here", fontSize = 13.sp) }
            }
            RangeSlider(
                value = selected.showFrom..selected.showTo,
                onValueChange = { onRange(it.start, it.endInclusive) },
                valueRange = 0f..1f,
                colors = sliderColors,
                modifier = Modifier.fillMaxWidth().semantics { contentDescription = "When this text shows" },
            )
        }
    }
}

private fun secs(ms: Int): String = String.format(Locale.US, "%.1f s", ms / 1000f)
