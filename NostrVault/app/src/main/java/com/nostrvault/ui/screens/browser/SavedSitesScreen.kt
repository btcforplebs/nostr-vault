package com.nostrvault.ui.screens.browser

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowDownward
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.nostrvault.ui.theme.BorderHairline
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.SuccessGreen
import com.nostrvault.ui.theme.Surface0
import com.nostrvault.ui.theme.WarningYellow
import com.nostrvault.ui.theme.ZapOrange

/**
 * The browser's star: empty saves the page on screen under a name, filled renames or removes it. The address is
 * taken when the star is tapped, so a page that moves on while the question is up changes nothing.
 */
@Composable
internal fun SavedSiteStar(address: String?, title: () -> String?, store: SavedSitesStore, showList: () -> Unit) {
    var asking by remember { mutableStateOf<StarQuestion?>(null) }
    val saved = store.siteAt(address) != null
    IconButton(
        onClick = {
            store.reload()
            when {
                address == null -> {}
                // The list itself says it can't be read.
                store.unreadable -> showList()
                else -> asking = StarQuestion(address, store.siteAt(address), title())
            }
        },
        enabled = address != null,
    ) {
        Icon(
            if (saved) NostrVaultIcons.StarFill else NostrVaultIcons.StarOutline,
            if (saved) "Saved site" else "Save site",
            tint = when { saved -> WarningYellow; address != null -> PrimaryText; else -> SecondaryText },
        )
    }
    asking?.let { SavedSiteQuestion(it, store) { asking = null } }
}

/** What the star's question is about. */
internal class StarQuestion(val address: String, val saved: SavedSite?, title: String?) {
    val name = saved?.name ?: SavedSite.suggestedName(title, address)
}

@Composable
internal fun SavedSiteQuestion(question: StarQuestion, store: SavedSitesStore, onDone: () -> Unit) {
    val saved = question.saved
    NameDialog(
        title = if (saved == null) "Save site" else "Saved site",
        address = SavedSite(name = "", address = question.address).shownAddress,
        start = question.name,
        yes = if (saved == null) "Save" else "Rename",
        onYes = { store.save(question.address, it) },
        onRemove = saved?.let { { store.remove(it) } },
        onDone = onDone,
    )
}

@Composable
private fun NameDialog(
    title: String, address: String, start: String, yes: String,
    onYes: (String) -> Unit, onRemove: (() -> Unit)?, onDone: () -> Unit,
) {
    var name by remember { mutableStateOf(TextFieldValue(start, TextRange(start.length))) }
    AlertDialog(
        onDismissRequest = onDone,
        title = { Text(title) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(address, color = SecondaryText, fontSize = 13.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                OutlinedTextField(
                    name, { name = it }, label = { Text("Name") }, singleLine = true, modifier = Modifier.fillMaxWidth(),
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
                )
            }
        },
        confirmButton = { TextButton(onClick = { onYes(name.text); onDone() }) { Text(yes) } },
        dismissButton = {
            Row {
                onRemove?.let { TextButton(onClick = { it(); onDone() }) { Text("Remove", color = ErrorRed) } }
                TextButton(onClick = onDone) { Text("Cancel") }
            }
        },
    )
}

/** The list over a page. */
@Composable
internal fun SavedSitesDialog(store: SavedSitesStore, onOpen: (SavedSite) -> Unit, onClose: () -> Unit) {
    Dialog(onClose, DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        SavedSitesScreen(store, onOpen, onClose)
    }
}

/** A title, Done, and the list. */
@Composable
internal fun SavedSitesScreen(store: SavedSitesStore, onOpen: (SavedSite) -> Unit, onClose: () -> Unit) {
    Column(Modifier.fillMaxSize().background(Surface0).statusBarsPadding().navigationBarsPadding()) {
        Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp, top = 4.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("Saved sites", color = PrimaryText, fontSize = 18.sp, fontWeight = FontWeight.SemiBold,
                modifier = Modifier.weight(1f).semantics { heading() })
            TextButton(onClick = onClose) { Text("Done", color = PrimaryText, fontWeight = FontWeight.SemiBold) }
        }
        SavedSitesList(store, onOpen)
    }
}

/** The list in place of a page, while the browser has none open. */
@Composable
internal fun SavedSitesStartPage(store: SavedSitesStore, onOpen: (SavedSite) -> Unit) {
    Column(Modifier.fillMaxSize().background(Surface0), horizontalAlignment = Alignment.CenterHorizontally) {
        Column(Modifier.widthIn(max = 700.dp).fillMaxSize()) {
            if (store.sites.isNotEmpty()) {
                Text("Saved sites", color = PrimaryText, fontSize = 22.sp, fontWeight = FontWeight.Bold,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp).semantics { heading() })
            }
            SavedSitesList(store, onOpen)
        }
    }
}

/** Draws only what is on this device, so opening it contacts no site (no site icons). */
@Composable
private fun SavedSitesList(store: SavedSitesStore, onOpen: (SavedSite) -> Unit) {
    LaunchedEffect(store) { store.reload() }
    var renaming by remember { mutableStateOf<SavedSite?>(null) }
    when {
        store.unreadable -> Note(
            NostrVaultIcons.Alert, "Can't read your saved sites",
            "The list on this device is damaged or from a newer version. Starting a new list keeps the old file.",
        ) {
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                OutlinedButton(onClick = store::reload) { Text("Try Again") }
                Button(onClick = store::startNewList) { Text("Start a New List") }
            }
        }
        store.sites.isEmpty() -> Note(NostrVaultIcons.StarOutline, "No saved sites yet", "Open a site, then tap the star to save it here.")
        else -> LazyColumn(Modifier.fillMaxSize()) {
            itemsIndexed(store.sites, key = { _, site -> site.id }) { i, site ->
                SiteRow(site, isFirst = i == 0, isLast = i == store.sites.lastIndex, store, onOpen) { renaming = site }
                HorizontalDivider(Modifier.padding(start = 56.dp), color = BorderHairline)
            }
        }
    }
    renaming?.let { site ->
        NameDialog("Rename site", site.shownAddress, site.name, "Save", { store.rename(site, it) }, null) { renaming = null }
    }
}

@Composable
private fun SiteRow(site: SavedSite, isFirst: Boolean, isLast: Boolean, store: SavedSitesStore, onOpen: (SavedSite) -> Unit, onRename: () -> Unit) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Row(
            Modifier.weight(1f).clickable { onOpen(site) }.heightIn(min = 64.dp).padding(start = 16.dp, top = 8.dp, bottom = 8.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            Icon(if (site.isMesh) NostrVaultIcons.Mesh else NostrVaultIcons.Globe, if (site.isMesh) "Mesh" else "Web",
                tint = if (site.isMesh) SuccessGreen else ZapOrange, modifier = Modifier.size(24.dp))
            Column {
                Text(site.name, color = PrimaryText, fontSize = 16.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Text(site.shownAddress, color = SecondaryText, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        Box {
            var open by remember { mutableStateOf(false) }
            IconButton(onClick = { open = true }) { Icon(NostrVaultIcons.More, "Options for ${site.name}", tint = SecondaryText) }
            DropdownMenu(open, { open = false }) {
                Choice("Rename", NostrVaultIcons.Edit) { open = false; onRename() }
                Choice("Move Up", NostrVaultIcons.ArrowUp, enabled = !isFirst) { open = false; store.move(site, -1) }
                Choice("Move Down", Icons.Filled.ArrowDownward, enabled = !isLast) { open = false; store.move(site, 1) }
                HorizontalDivider(color = BorderHairline)
                DropdownMenuItem(
                    text = { Text("Remove", color = ErrorRed) }, onClick = { open = false; store.remove(site) },
                    leadingIcon = { Icon(NostrVaultIcons.Delete, null, tint = ErrorRed) },
                )
            }
        }
    }
}

@Composable
private fun Choice(text: String, icon: ImageVector, enabled: Boolean = true, onClick: () -> Unit) =
    DropdownMenuItem(text = { Text(text) }, onClick = onClick, enabled = enabled, leadingIcon = { Icon(icon, null) })

/** In the middle, and scrolling when large text or the keyboard leaves too little room. */
@Composable
private fun Note(icon: ImageVector, title: String, detail: String, buttons: @Composable () -> Unit = {}) {
    Box(Modifier.fillMaxSize(), Alignment.Center) {
        Column(
            Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 28.dp, vertical = 16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp), horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Icon(icon, null, tint = SecondaryText, modifier = Modifier.size(36.dp))
            Text(title, color = PrimaryText, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center)
            Text(detail, color = SecondaryText, fontSize = 15.sp, textAlign = TextAlign.Center)
            buttons()
        }
    }
}

/** Says a change to the list didn't reach the disk. */
@Composable
internal fun SavedSitesChangeFailed(store: SavedSitesStore) {
    if (!store.changeFailed) return
    AlertDialog(
        onDismissRequest = { store.changeFailed = false },
        title = { Text("Couldn't save the change") },
        text = { Text("Your saved sites are as they were. Check that this device has free space, then try again.") },
        confirmButton = { TextButton(onClick = { store.changeFailed = false }) { Text("OK") } },
    )
}
