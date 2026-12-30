package com.nostrvault.ui.screens.settings

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.BuildConfig
import com.nostrvault.service.DMService
import com.nostrvault.service.NostrService
import com.nostrvault.service.feedback.FeedbackForm
import com.nostrvault.service.feedback.FeedbackProgress
import com.nostrvault.service.feedback.FeedbackSender
import com.nostrvault.ui.components.DiscardPrompt
import com.nostrvault.ui.components.rememberDiscardGuard
import com.nostrvault.ui.theme.*
import dagger.hilt.android.lifecycle.HiltViewModel
import javax.inject.Inject

/** Holds the answers, so turning the phone or a failed send never loses them. */
@HiltViewModel
class SendFeedbackViewModel @Inject constructor(
    dmService: DMService,
    nostrService: NostrService,
) : ViewModel() {
    private val sender = FeedbackSender(dmService, nostrService, viewModelScope)
    val progress = sender.progress

    var answers by mutableStateOf(emptyMap<FeedbackForm.Question, String>())
    var addsDevice by mutableStateOf(true)

    fun form(device: String) = FeedbackForm(device, answers, addsDevice)

    fun send(form: FeedbackForm) { form.message?.let(sender::send) }

    /** The form was closed: the next one opens empty. */
    fun clear() {
        sender.reset()
        answers = emptyMap()
        addsDevice = true
    }
}

/**
 * Settings › About › Send feedback: five optional questions that go to the
 * Nostr Vault account as one private message, only when Send is tapped.
 * Twin: SendFeedbackView.swift.
 */
@Composable
fun SendFeedbackScreen(onClose: () -> Unit, viewModel: SendFeedbackViewModel = hiltViewModel()) {
    val progress by viewModel.progress.collectAsState()
    val tablet = LocalConfiguration.current.smallestScreenWidthDp >= 600
    val device = FeedbackForm.deviceLine(
        BuildConfig.VERSION_NAME, BuildConfig.VERSION_CODE, if (tablet) "Android tablet" else "Android phone",
    )
    val form = viewModel.form(device)
    val guard = rememberDiscardGuard()
    // Once it is on its way the words are in Messages, so closing loses nothing.
    val changed = form.isAnswered && progress != FeedbackProgress.Sending && progress != FeedbackProgress.Sent
    SideEffect { guard.changed = changed }
    val leave = {
        if (progress != FeedbackProgress.Signing) guard.leave { viewModel.clear(); onClose() }
    }

    Dialog(
        onDismissRequest = leave,
        properties = DialogProperties(
            usePlatformDefaultWidth = false, decorFitsSystemWindows = false, dismissOnClickOutside = false,
        ),
    ) {
        DiscardPrompt(guard, "feedback")
        Surface(Modifier.fillMaxSize(), color = WindowBackground) {
            Column(Modifier.fillMaxSize().systemBarsPadding().imePadding()) {
                TopRow(form, progress, onLeave = leave, onSend = { viewModel.send(form) })
                if (progress == FeedbackProgress.Sent) {
                    SentPage()
                } else {
                    StatusLine(progress)
                    Questions(viewModel, form, enabled = !progress.isBusy)
                }
            }
        }
    }
}

@Composable
private fun TopRow(form: FeedbackForm, progress: FeedbackProgress, onLeave: () -> Unit, onSend: () -> Unit) {
    val colors = ButtonDefaults.textButtonColors(contentColor = LocalNostrVaultColors.current.primaryText)
    Box(Modifier.fillMaxWidth().height(52.dp).padding(horizontal = 4.dp)) {
        Text(
            "Send feedback", color = PrimaryText, fontSize = 17.sp, fontWeight = FontWeight.SemiBold,
            modifier = Modifier.align(Alignment.Center).semantics { heading() },
        )
        if (progress == FeedbackProgress.Sent) {
            TextButton(onLeave, Modifier.align(Alignment.CenterEnd), colors = colors) {
                Text("Done", fontSize = 17.sp, fontWeight = FontWeight.Bold)
            }
        } else {
            TextButton(onLeave, Modifier.align(Alignment.CenterStart), enabled = progress != FeedbackProgress.Signing, colors = colors) {
                Text(if (progress == FeedbackProgress.Sending) "Close" else "Cancel", fontSize = 17.sp)
            }
            TextButton(onSend, Modifier.align(Alignment.CenterEnd), enabled = form.isAnswered && !progress.isBusy, colors = colors) {
                Text("Send", fontSize = 17.sp, fontWeight = FontWeight.Bold)
            }
        }
    }
}

/** Above the questions, where the keyboard can't cover it. */
@Composable
private fun StatusLine(progress: FeedbackProgress) {
    if (!progress.isBusy && progress !is FeedbackProgress.Failed) return
    Row(
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 20.dp, vertical = 10.dp)
            .semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite },
    ) {
        if (progress is FeedbackProgress.Failed) {
            Icon(NostrVaultIcons.Alert, contentDescription = null, tint = ErrorRed, modifier = Modifier.size(18.dp))
            Text("Not sent. Your answers are still here. ${progress.why}", color = ErrorRed, fontSize = 15.sp)
        } else {
            CircularProgressIndicator(Modifier.size(18.dp), color = SecondaryText, strokeWidth = 2.dp)
            Text("Sending…", color = SecondaryText, fontSize = 15.sp)
        }
    }
}

@Composable
private fun Questions(viewModel: SendFeedbackViewModel, form: FeedbackForm, enabled: Boolean) {
    val colors = LocalNostrVaultColors.current
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 8.dp),
    ) {
        Text(
            "Answer any of these. It goes to Nostr Vault as a private message from your account, and a copy stays in your Messages.",
            color = SecondaryText, fontSize = 15.sp,
        )
        FeedbackForm.Question.entries.forEach { question ->
            Text(
                question.words, color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                modifier = Modifier.padding(top = 20.dp, bottom = 6.dp),
            )
            OutlinedTextField(
                value = viewModel.answers[question].orEmpty(),
                onValueChange = { viewModel.answers += question to it },
                enabled = enabled,
                placeholder = { Text("Optional", color = TertiaryText) },
                minLines = 2,
                maxLines = 8,
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
                colors = OutlinedTextFieldDefaults.colors(
                    focusedTextColor = PrimaryText,
                    unfocusedTextColor = PrimaryText,
                    disabledTextColor = SecondaryText,
                    cursorColor = colors.primary,
                    focusedBorderColor = colors.primary,
                ),
                modifier = Modifier.fillMaxWidth().semantics { contentDescription = question.words },
            )
        }
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .fillMaxWidth()
                .padding(top = 20.dp)
                .toggleable(form.addsDevice, enabled = enabled, role = Role.Switch) { viewModel.addsDevice = it },
        ) {
            Column(Modifier.weight(1f).padding(end = 12.dp)) {
                Text("Add app version and device", color = PrimaryText, fontSize = 16.sp)
                Text(form.device, color = SecondaryText, fontSize = 12.sp)
            }
            Switch(
                checked = form.addsDevice,
                onCheckedChange = null,
                enabled = enabled,
                // As the mesh pages' switches: the default knob can't be seen on its track when off.
                colors = SwitchDefaults.colors(
                    checkedThumbColor = OnAccent, checkedTrackColor = colors.primary,
                    uncheckedThumbColor = Color.White, uncheckedTrackColor = lightOr(Surface3, Color(0xFF39393D)),
                    uncheckedBorderColor = Color.Transparent,
                ),
            )
        }
        Text("Nothing else is added.", color = SecondaryText, fontSize = 12.sp, modifier = Modifier.padding(top = 8.dp, bottom = 24.dp))
    }
}

@Composable
private fun SentPage() {
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically),
        modifier = Modifier.fillMaxSize().padding(24.dp).semantics { liveRegion = LiveRegionMode.Polite },
    ) {
        Icon(Icons.Default.CheckCircle, contentDescription = null, tint = SuccessGreen, modifier = Modifier.size(44.dp))
        Text("Sent. Thank you!", color = PrimaryText, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
        Text(
            "If Nostr Vault answers, you'll see it in Messages.",
            color = SecondaryText, fontSize = 15.sp, textAlign = TextAlign.Center,
        )
    }
}
