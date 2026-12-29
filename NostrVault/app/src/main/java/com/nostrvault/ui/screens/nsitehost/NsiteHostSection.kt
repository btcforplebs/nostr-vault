package com.nostrvault.ui.screens.nsitehost

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.compose.LifecycleResumeEffect
import com.nostrvault.service.nsitehost.NsiteHost
import com.nostrvault.service.nsitehost.NsiteHostLogic
import com.nostrvault.service.nsitehost.NsiteNode
import com.nostrvault.service.nsitehost.NsiteRunner
import com.nostrvault.service.nsitehost.NsiteSite
import com.nostrvault.ui.screens.devices.MeshDivider
import com.nostrvault.ui.screens.devices.MeshSection
import com.nostrvault.ui.screens.devices.MeshSwitchRow
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.SuccessGreen
import org.fips.client.FipsNodeClient

/**
 * Your devices › Host your sites: the account's sites, published from the Mac, served from this phone, each at
 * `http://<FIPS Node npub>.fips:<port>/` ([NsiteHost]). iPhone twin: `NsitePhoneHostSection.swift`.
 */
@Composable
internal fun NsiteHostSection(viewModel: NsiteHostViewModel = hiltViewModel()) {
    val view by viewModel.view.collectAsState()
    val states by viewModel.states.collectAsState()
    val account by viewModel.account.collectAsState()
    var missing by remember { mutableStateOf(viewModel.missing()) }
    /** The site being switched on while Android asks for the OK; "" when only the OK was asked for. */
    var asking by remember { mutableStateOf<String?>(null) }
    var denied by remember { mutableStateOf(false) }

    LaunchedEffect(account.hex) { viewModel.load() }
    // FIPS Node may have been installed, or let in, while the person was away.
    LifecycleResumeEffect(Unit) {
        missing = viewModel.missing()
        onPauseOrDispose { }
    }
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { ok ->
        denied = !ok
        missing = viewModel.missing()
        asking?.takeIf { ok && it.isNotEmpty() }?.let { viewModel.setOn(it, true) }
        asking = null
    }
    fun askFor(key: String) {
        asking = key
        ask.launch(FipsNodeClient.PERMISSION)
    }

    val shown = view.shown(account.hex)
    MeshSection(NsiteHostText.TITLE, footer = if (shown.isEmpty()) null else NsiteHostText.footer(account.ownRelay)) {
        if (shown.isEmpty() && view.problem == null) {
            SiteLine(if (view.loaded) NsiteHostText.NO_SITES else NsiteHostText.LOOKING, Modifier.padding(vertical = 14.dp))
            if (view.loaded && account.hex.isNotEmpty() && !account.remoteSigner) {
                SiteLine(NsiteHostLogic.NEEDS_REMOTE_SIGNER, Modifier.padding(bottom = 14.dp))
            }
        }
        shown.forEachIndexed { i, site ->
            if (i > 0) MeshDivider()
            NsiteRow(site, view, states[site.key]) { on ->
                if (on && viewModel.missing() == NsiteNode.Why.NEEDS_OK) askFor(site.key) else viewModel.setOn(site.key, on)
            }
        }
        // A site that is on says it on its own row.
        missing?.takeIf { shown.none { it.key in view.wanted } }?.let { why ->
            SiteLine(why.line, Modifier.padding(vertical = 10.dp), ErrorRed)
        }
        if (missing == NsiteNode.Why.NEEDS_OK) {
            if (denied) SiteLine(NsiteHostText.DENIED, Modifier.padding(bottom = 4.dp))
            SiteButton("Allow") { askFor("") }
        }
        view.problem?.let { SiteLine(it, Modifier.padding(vertical = 10.dp), ErrorRed) }
        if (view.book.sites.isNotEmpty()) {
            MeshDivider()
            MeshSwitchRow("Start my sites when Nostr Vault opens", null, view.book.startWithApp, onChange = viewModel::setStartWithApp)
        }
    }
}

@Composable
private fun NsiteRow(site: NsiteSite, view: NsiteHost.View, state: NsiteRunner.State?, onChange: (Boolean) -> Unit) {
    val clipboard = LocalClipboardManager.current
    val on = site.key in view.wanted
    val link = (state as? NsiteRunner.State.Hosting)?.link
    var copied by remember(link) { mutableStateOf(false) }
    Column {
        MeshSwitchRow(site.name, NsiteHostLogic.detailLine(site), on, onChange = onChange)
        when (state) {
            is NsiteRunner.State.Hosting -> {
                SiteLine("Hosting on the mesh", color = SuccessGreen)
                SelectionContainer {
                    Text(state.link, color = PrimaryText, fontSize = 12.sp, lineHeight = 16.sp, fontFamily = FontFamily.Monospace)
                }
            }
            NsiteRunner.State.Starting -> SiteLine("Starting…")
            is NsiteRunner.State.Down -> SiteLine(state.why, color = ErrorRed)
            null -> Unit
        }
        view.held[site.key]?.let { SiteLine(NsiteHostLogic.filesLine(it, NsiteHostLogic.blobs(site.version.paths).size)) }
        view.coming[site.key]?.let { SiteLine(NsiteHostLogic.comingLine(it.here, it.total)) }
        if (link != null) {
            SiteButton(if (copied) "Copied" else "Copy link") {
                clipboard.setText(AnnotatedString(link))
                copied = true
            }
        }
        Spacer(Modifier.height(8.dp))
    }
}

@Composable
private fun SiteLine(text: String, modifier: Modifier = Modifier, color: Color = SecondaryText) =
    Text(text, color = color, fontSize = 13.sp, lineHeight = 18.sp, modifier = modifier)

@Composable
private fun SiteButton(text: String, onClick: () -> Unit) =
    TextButton(onClick = onClick, contentPadding = PaddingValues(0.dp)) {
        Text(text, color = LocalNostrVaultColors.current.primary, fontSize = 15.sp)
    }

/** The page's words: the iPhone's, but for what Android does in the background. */
internal object NsiteHostText {
    const val TITLE = "Host your sites"
    const val LOOKING = "Looking for your sites…"
    const val NO_SITES = "No site yet. Host one from Nostr Vault on your Mac; it comes to this phone with the rest of your Vault."
    const val DENIED = "If Android doesn't ask again: Settings › Apps › Nostr Vault › Permissions."

    /** With another relay app in the Vault's place, Android stops Nostr Vault soon after it leaves the screen. */
    fun footer(ownRelay: Boolean): String = "A site that is on is open to anyone on the FIPS mesh who has the link, while Nostr Vault is " +
        (if (ownRelay) "running, also in the background" else "open on screen") +
        ". Hosting keeps the phone awake, so keep it on a charger. Links from this phone are its own, not your Mac's."
}
