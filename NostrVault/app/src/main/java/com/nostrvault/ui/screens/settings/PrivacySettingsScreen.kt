package com.nostrvault.ui.screens.settings

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.WindowBackground

/**
 * Privacy: lookups that send a request signed by your key to a third party,
 * naming whose profile or which article you are looking at. Each is off until
 * turned on here (iOS PrivacySettingsView).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PrivacySettingsScreen(
    onBack: () -> Unit,
    viewModel: AdvancedSettingsViewModel = hiltViewModel(),
) {
    val config by viewModel.config.collectAsState()

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Privacy") },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(NostrVaultIcons.Back, contentDescription = "Back")
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = WindowBackground,
                    titleContentColor = PrimaryText,
                    navigationIconContentColor = PrimaryText,
                ),
            )
        },
        containerColor = WindowBackground,
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .verticalScroll(rememberScrollState())
                .padding(16.dp),
        ) {
            SectionLabel("Articles")
            ToggleRow("Check Fanfares Articles", config.fanfaresAutoCheck, viewModel::setFanfaresAutoCheck, SettingsHelp.PRIVACY_FANFARES)
            Caption("Off, a locked Fanfares article opens when you tap Already paid?")

            Spacer(Modifier.height(20.dp))

            OpenLinksSection()

            Spacer(Modifier.height(12.dp))

            LinkPreviewsSection()

            Spacer(Modifier.height(20.dp))

            PodcastShareSettingsSection()

            Spacer(Modifier.height(32.dp))
        }
    }
}

/** Links: the in-app browser's switch (iOS PrivacySettingsView "Links"). */
@Composable
private fun OpenLinksSection() {
    val context = androidx.compose.ui.platform.LocalContext.current
    var on by androidx.compose.runtime.remember {
        androidx.compose.runtime.mutableStateOf(com.nostrvault.ui.screens.browser.InAppBrowser.opensLinksInApp(context))
    }
    SectionLabel("Links")
    ToggleRow("Open Links in Nostr Vault", on, {
        on = it
        com.nostrvault.ui.screens.browser.InAppBrowser.setOpensLinksInApp(context, it)
    })
    Caption(
        "On, web links open in Nostr Vault's own browser, which keeps nothing after you close it. Off, they open in " +
            "your default browser. .fips sites always open in Nostr Vault, over the mesh, so their address never goes to the internet.",
    )
}

/** Link previews: whether link cards fetch anything (iOS PrivacySettingsView / web settings, same switch). */
@Composable
private fun LinkPreviewsSection() {
    val context = androidx.compose.ui.platform.LocalContext.current
    val on = com.nostrvault.util.LinkPreviewPrefs.loads(context)
    // Under the same "Links" section as Open Links, as on Apple and web (UX pass 2026-12-09).
    ToggleRow("Load Link Previews", on, { com.nostrvault.util.LinkPreviewPrefs.setLoads(context, it) })
    Caption(
        "Previews are fetched by this device from the linked site. That site sees your IP address. " +
            "Off, a link shows only its domain and nothing is fetched.",
    )
}
