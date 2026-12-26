package com.nostrvault.ui.screens.groups

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.groups.GroupAdminFrames
import com.nostrvault.service.BlossomService
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.launch

/**
 * A group's name, about, photo and open/closed: the fields of Create a group
 * and Edit group. The photo goes up to your Blossom servers (GroupPhotoUpload)
 * and only its https link goes in the 9002.
 * Apple twin: Views/Groups/GroupDetailsForm.swift.
 */
@Composable
internal fun GroupDetailsForm(
    details: GroupAdminFrames.Details,
    /** One edit, made on the details as they are at that moment: a photo can finish long after it was picked. */
    onEdit: ((GroupAdminFrames.Details) -> GroupAdminFrames.Details) -> Unit,
    enabled: Boolean,
    blossom: BlossomService,
    uploading: Boolean,
    onUploading: (Boolean) -> Unit,
    onError: (String?) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val accent = LocalNostrVaultColors.current.primary
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        onUploading(true)
        onError(null)
        scope.launch {
            val photo = GroupPhotoUpload.upload(context, uri, blossom)
            onUploading(false)
            if (photo == null) onError("The photo didn't upload. Check your media servers and try again.")
            else onEdit { it.copy(picture = photo.url) }
        }
    }

    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(vertical = 8.dp)) {
        GroupPicture(details.picture.takeIf { it.lowercase().startsWith("https://") }, 64.dp)
        Spacer(Modifier.width(14.dp))
        if (uploading) CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp)
        else Column {
            Text(
                if (details.picture.isEmpty()) "Add a photo" else "Change photo",
                color = if (enabled) accent else SecondaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                modifier = Modifier.clickable(enabled = enabled) {
                    picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
                }.padding(vertical = 4.dp),
            )
            if (details.picture.isNotEmpty()) Text(
                "Remove photo", color = if (enabled) ErrorRed else SecondaryText, fontSize = 14.sp,
                modifier = Modifier.clickable(enabled = enabled) { onEdit { it.copy(picture = "") } }.padding(vertical = 4.dp),
            )
        }
    }
    FormField(details.name, { typed -> onEdit { it.copy(name = typed) } }, "Name", enabled, single = true)
    FormField(details.about, { typed -> onEdit { it.copy(about = typed) } }, "About (optional)", enabled, single = false)
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth().padding(top = 12.dp)
            .background(SecondaryGroupedBg, RoundedCornerShape(12.dp)).padding(horizontal = 16.dp, vertical = 10.dp),
    ) {
        Column(Modifier.weight(1f)) {
            Text("Invite only", color = PrimaryText, fontSize = 15.sp)
            Text(
                if (details.closed) "People join with an invite code."
                else "Anyone with the group's link can join.",
                color = SecondaryText, fontSize = 13.sp,
            )
        }
        Switch(checked = details.closed, onCheckedChange = { closed -> onEdit { it.copy(closed = closed) } }, enabled = enabled)
    }
}

@Composable
internal fun FormField(value: String, onChange: (String) -> Unit, label: String, enabled: Boolean, single: Boolean) {
    OutlinedTextField(
        value = value,
        onValueChange = onChange,
        placeholder = { Text(label, color = SecondaryText) },
        singleLine = single,
        maxLines = if (single) 1 else 5,
        enabled = enabled,
        colors = OutlinedTextFieldDefaults.colors(focusedTextColor = PrimaryText, unfocusedTextColor = PrimaryText),
        modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp),
    )
}
