package com.nostrvault.ui.screens.calls

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.ViewModel
import com.nostrvault.service.calls.CallSettings
import com.nostrvault.service.calls.CallSettingsStore
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.TertiaryGroupedBg
import com.nostrvault.ui.theme.WindowBackground
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.StateFlow
import javax.inject.Inject

@HiltViewModel
class CallSettingsViewModel @Inject constructor(private val store: CallSettingsStore) : ViewModel() {
    val settings: StateFlow<CallSettings> = store.settings
    fun setRing(s: Int) = store.setRingSeconds(s)
    fun setStale(s: Int) = store.setStaleSeconds(s)
}

/** Settings › Calls: the two numbers Logen made settings (web `CallsPage.jsx`, same words and choices). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CallSettingsScreen(onBack: () -> Unit, viewModel: CallSettingsViewModel = hiltViewModel()) {
    val settings by viewModel.settings.collectAsState()
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Calls") },
                navigationIcon = { IconButton(onClick = onBack) { Icon(NostrVaultIcons.Back, contentDescription = "Back") } },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = WindowBackground, titleContentColor = PrimaryText, navigationIconContentColor = PrimaryText,
                ),
            )
        },
        containerColor = WindowBackground,
    ) { padding ->
        Column(Modifier.fillMaxSize().padding(padding).verticalScroll(rememberScrollState()).padding(16.dp)) {
            Surface(shape = RoundedCornerShape(12.dp), color = SecondaryGroupedBg, modifier = Modifier.fillMaxWidth()) {
                Column {
                    SecondsPicker("Ring for", settings.ringSeconds, CallWords.RING_CHOICES, viewModel::setRing)
                    HorizontalDivider(color = TertiaryGroupedBg, thickness = 0.5.dp)
                    SecondsPicker("Ignore call signals older than", settings.staleSeconds, CallWords.STALE_CHOICES, viewModel::setStale)
                }
            }
            Spacer(Modifier.height(8.dp))
            Text(CallWords.CALLS_NOTE, color = SecondaryText, fontSize = 13.sp, modifier = Modifier.padding(horizontal = 8.dp))
        }
    }
}

@Composable
private fun SecondsPicker(title: String, value: Int, choices: List<Int>, onPick: (Int) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth().clickable { open = true }.padding(horizontal = 16.dp, vertical = 14.dp),
    ) {
        Text(title, color = PrimaryText, fontSize = 15.sp, modifier = Modifier.weight(1f))
        Box {
            Text(CallWords.seconds(value), color = SecondaryText, fontSize = 15.sp)
            DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
                (choices + value).distinct().sorted().forEach { s ->
                    DropdownMenuItem(
                        text = { Text(CallWords.seconds(s)) },
                        trailingIcon = if (s == value) { { Icon(NostrVaultIcons.Check, contentDescription = null) } } else null,
                        onClick = { onPick(s); open = false },
                    )
                }
            }
        }
    }
}
