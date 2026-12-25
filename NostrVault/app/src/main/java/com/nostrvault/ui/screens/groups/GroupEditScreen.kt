package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.data.model.groups.GroupAdminFrames
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.WindowBackground
import kotlinx.coroutines.launch

/**
 * "Edit group" for an admin: the same fields as Create, filled from the
 * relay's 39000. Save sends one full 9002 (every field, plus the 39000's other
 * tags carried over) and closes once the relay takes it.
 * Apple twin: Views/Groups/GroupEditView.swift.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GroupEditScreen(
    ref: GroupRef,
    onDone: () -> Unit,
    viewModel: GroupsViewModel = hiltViewModel(),
) {
    val states by viewModel.states.collectAsState()
    val info = states[ref]?.info
    // Filled once from what the relay has; a later 39000 doesn't overwrite your typing.
    var details by remember(info != null) { mutableStateOf(GroupAdminFrames.Details.from(info)) }
    var saving by remember { mutableStateOf(false) }
    var uploading by remember { mutableStateOf(false) }
    var failure by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    val changed = info != null && details != GroupAdminFrames.Details.from(info)
    val canSave = viewModel.canSign && changed && details.name.isNotBlank() && !saving && !uploading

    fun save() {
        saving = true
        failure = null
        scope.launch {
            val why = viewModel.groups.admin.edit(ref, details)
            saving = false
            if (why == null) onDone() else failure = why
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Edit group", fontSize = 17.sp, fontWeight = FontWeight.SemiBold) },
                navigationIcon = { TextButton(onClick = onDone) { Text("Cancel", color = PrimaryText) } },
                actions = {
                    if (saving) CircularProgressIndicator(Modifier.size(22.dp).padding(end = 4.dp), strokeWidth = 2.dp)
                    else TextButton(onClick = ::save, enabled = canSave) {
                        Text("Save", color = if (canSave) LocalNostrVaultColors.current.primary else SecondaryText, fontWeight = FontWeight.SemiBold)
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = WindowBackground, titleContentColor = PrimaryText),
            )
        },
        containerColor = WindowBackground,
    ) { padding ->
        Column(Modifier.fillMaxSize().padding(padding).imePadding().verticalScroll(rememberScrollState()).padding(16.dp)) {
            if (info == null) {
                CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp)
                return@Column
            }
            GroupDetailsForm(
                details = details,
                onEdit = { edit -> details = edit(details); failure = null },
                enabled = !saving,
                blossom = viewModel.blossomService,
                uploading = uploading,
                onUploading = { uploading = it },
                onError = { failure = it },
            )
            failure?.let { Text("Not saved: $it", color = ErrorRed, fontSize = 14.sp, modifier = Modifier.padding(top = 12.dp)) }
        }
    }
}
