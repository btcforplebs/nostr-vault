package com.nostrvault.ui.screens

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.relay.HavenBridge
import com.nostrvault.service.MempoolApiService
import com.nostrvault.service.NostrService
import com.nostrvault.ui.theme.*
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.json.JSONObject
import java.text.NumberFormat
import javax.inject.Inject

/**
 * Bitcoin on-chain sweep: send all funds from the Nostr-derived taproot address
 * to an external address. Port of iOS BitcoinSweepView + BitcoinSweepDisclaimerView:
 * a 3-step safety disclaimer, live balance, fee-tier selection and a dust guard.
 */
data class SweepFeeEstimates(val economy: Int, val normal: Int, val fast: Int) {
    fun rate(tier: SweepFeeTier): Int = when (tier) {
        SweepFeeTier.ECONOMY -> economy
        SweepFeeTier.NORMAL -> normal
        SweepFeeTier.FAST -> fast
    }

    companion object {
        /** The engine's answer, or null when the lookup failed ({"error":…}) or a rate is missing: never a guess. */
        fun parse(answer: String?): SweepFeeEstimates? = runCatching {
            val fees = Json.parseToJsonElement(answer!!).jsonObject
            fun rate(name: String) = fees.getValue(name).jsonPrimitive.int.also { require(it >= 1) }
            SweepFeeEstimates(economy = rate("economyFee"), normal = rate("halfHourFee"), fast = rate("fastestFee"))
        }.getOrNull()
    }
}
data class SweepSuccess(val txid: String, val amount: Long, val fee: Long)

/**
 * What the confirm step shows and then sends: exactly this address at exactly
 * this rate, even if fee estimates land while it is open. iOS: PendingSweep.
 * [balanceSats] and [utxoCount] are the balance the user confirmed; the sweep
 * signs only if the address still holds exactly that (haven-go
 * SweepSnapshotToAddressC), so an output arriving or leaving after the confirm
 * cannot change the amount or fee.
 */
data class PendingSweep(
    val address: String,
    val feeRate: Int,
    val amount: Long,
    val fee: Long,
    val balanceSats: Long,
    val utxoCount: Int,
) {
    companion object {
        /** Outputs at or under this are dust and would not relay. */
        const val DUST_LIMIT = 546L

        /**
         * Size of the sweep, which spends every unspent output, confirmed or not,
         * into one taproot output. Same as estimateSweepVsize in haven-go/bitcoin.go:
         * 111 vB for one input, 169 for two.
         */
        fun estimatedVsize(utxoCount: Int): Long {
            val inputs = utxoCount.coerceAtLeast(1).toLong()
            val nonWitness = 10 + 41 * inputs + 43
            val witness = 2 + 66 * inputs
            return (nonWitness * 4 + witness + 3) / 4
        }

        /**
         * The sweep the form describes, or null when the address is not a valid
         * mainnet address or what is left after the fee is dust.
         */
        fun from(destination: String, balanceSats: Long?, utxoCount: Int, feeRate: Int): PendingSweep? {
            val address = BitcoinAddress.normalizedMainnet(destination) ?: return null
            if (balanceSats == null || utxoCount < 1) return null
            val fee = estimatedVsize(utxoCount) * feeRate
            val amount = (balanceSats - fee).coerceAtLeast(0L)
            if (amount <= DUST_LIMIT) return null
            return PendingSweep(address, feeRate, amount, fee, balanceSats, utxoCount)
        }
    }
}

enum class SweepFeeTier(val label: String) { ECONOMY("Economy"), NORMAL("Normal"), FAST("Fast") }

@HiltViewModel
class BitcoinSweepViewModel internal constructor(
    private val nostrService: NostrService,
    private val mempoolApi: MempoolApiService,
    addressOf: (String) -> String?,
    private val fetchFees: () -> String?,
) : ViewModel() {
    @Inject constructor(nostrService: NostrService, mempoolApi: MempoolApiService) :
        this(nostrService, mempoolApi, HavenBridge::deriveTaprootAddress, HavenBridge::fetchFeeEstimates)

    val fromAddress: String? = nostrService.ownerHexPubkey
        .takeIf { it.isNotEmpty() }
        ?.let(addressOf)

    private val _balanceSats = MutableStateFlow<Long?>(null)
    val balanceSats = _balanceSats.asStateFlow()

    /** Unspent outputs the sweep will spend; the fee grows with each. */
    private val _utxoCount = MutableStateFlow(1)
    val utxoCount = _utxoCount.asStateFlow()

    private val _feeEstimates = MutableStateFlow<SweepFeeEstimates?>(null)
    val feeEstimates = _feeEstimates.asStateFlow()

    private val _busy = MutableStateFlow(false)
    val busy = _busy.asStateFlow()

    private val _error = MutableStateFlow<String?>(null)
    val error = _error.asStateFlow()

    private val _success = MutableStateFlow<SweepSuccess?>(null)
    val success = _success.asStateFlow()

    /** The last balance or fee lookup failed, and no other is running: the page offers Try again. */
    private val _lookupFailed = MutableStateFlow(false)
    val lookupFailed = _lookupFailed.asStateFlow()

    private var lookup: Job? = null

    init { lookUp() }

    private companion object { const val FEE_LOOKUP_MS = 20_000L }

    /** Asks for the balance and the fee rates, whichever isn't known yet. */
    fun lookUp() {
        if (lookup?.isActive == true) return
        _lookupFailed.value = false
        lookup = viewModelScope.launch {
            val balance = launch {
                if (_balanceSats.value != null) return@launch
                val funds = fromAddress?.let { mempoolApi.fetchAddressFunds(it) } ?: return@launch
                _utxoCount.value = funds.utxoCount
                _balanceSats.value = funds.balanceSats
            }
            if (_feeEstimates.value == null) {
                // The engine's call has no time limit of its own: on a dead connection this stops waiting for it.
                val answer = viewModelScope.async(Dispatchers.IO) { fetchFees() }
                _feeEstimates.value = SweepFeeEstimates.parse(withTimeoutOrNull(FEE_LOOKUP_MS) { answer.await() })
            }
            balance.join()
            _lookupFailed.value = _balanceSats.value == null || _feeEstimates.value == null
        }
    }

    /** Sends [sweep] after the confirm step; only an address that still checks out goes. */
    fun sweep(sweep: PendingSweep) {
        if (_busy.value) return
        val destAddr = sweep.address
        if (BitcoinAddress.normalizedMainnet(destAddr) != destAddr) {
            _error.value = "Not a valid Bitcoin mainnet address."
            return
        }
        val feeRate = sweep.feeRate
        viewModelScope.launch {
            _busy.value = true
            _error.value = null
            try {
                val nsecHex = nostrService.resolveOwnerSecretKey()
                if (nsecHex == null) {
                    _error.value = "Could not access private key. Unlock your wallet first."
                    return@launch
                }
                val json = withContext(Dispatchers.IO) {
                    HavenBridge.sweepSnapshotToAddress(nsecHex, destAddr, feeRate, sweep.balanceSats, sweep.utxoCount)
                }
                parseResult(json)
            } catch (e: Exception) {
                _error.value = "Error: ${e.message}"
            } finally {
                _busy.value = false
            }
        }
    }

    private fun parseResult(json: String?) {
        if (json == null) { _error.value = "Sweep failed (no response)."; return }
        try {
            val obj = JSONObject(json)
            val err = obj.optString("error")
            if (err.isNotEmpty()) { _error.value = err; return }
            val txid = obj.optString("txid")
            if (txid.isEmpty()) { _error.value = "Sweep failed."; return }
            _success.value = SweepSuccess(
                txid = txid,
                amount = obj.optLong("amount"),
                fee = obj.optLong("fee"),
            )
        } catch (_: Exception) {
            _error.value = "Could not parse sweep response."
        }
    }
}

private fun formatSats(sats: Long): String =
    NumberFormat.getIntegerInstance().format(sats) + " sats"

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun BitcoinSweepScreen(
    onBack: () -> Unit,
    viewModel: BitcoinSweepViewModel = hiltViewModel(),
) {
    val busy by viewModel.busy.collectAsState()
    val error by viewModel.error.collectAsState()
    val success by viewModel.success.collectAsState()
    val balance by viewModel.balanceSats.collectAsState()
    val utxoCount by viewModel.utxoCount.collectAsState()
    val feeEstimates by viewModel.feeEstimates.collectAsState()

    val lookupFailed by viewModel.lookupFailed.collectAsState()
    // Leaving stops the page, and with it the answer to a sweep already on its way: it stays open until that is known.
    val leave = { if (!busy) onBack() }
    BackHandler(enabled = busy) {}

    // 0 = warning page 1, 1 = warning page 2, 2 = disclaimer, 3 = sweep form. Kept when the phone is turned.
    var step by rememberSaveable { mutableStateOf(0) }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Sweep Bitcoin") },
                navigationIcon = {
                    IconButton(onClick = leave, enabled = !busy) {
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
        Box(modifier = Modifier.fillMaxSize().padding(padding)) {
            when {
                success != null -> SweepSuccessView(success!!)
                step == 0 -> SweepWarningPage1(onCancel = leave, onContinue = { step = 1 })
                step == 1 -> SweepWarningPage2(onBack = { step = 0 }, onContinue = { step = 2 })
                step == 2 -> SweepDisclaimerPage(
                    balanceLoaded = balance != null,
                    lookupFailed = balance == null && lookupFailed,
                    onRetry = viewModel::lookUp,
                    onBack = { step = 1 },
                    onProceed = { step = 3 },
                )
                else -> SweepForm(
                    balance = balance,
                    utxoCount = utxoCount,
                    feeEstimates = feeEstimates,
                    busy = busy,
                    error = error,
                    lookupFailed = lookupFailed,
                    onRetry = viewModel::lookUp,
                    onSweep = viewModel::sweep,
                )
            }
        }
    }
}

// ── Warning page 1 ───────────────────────────────────────────────
@Composable
private fun SweepWarningPage1(onCancel: () -> Unit, onContinue: () -> Unit) {
    Column(
        modifier = Modifier.fillMaxSize().padding(24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Spacer(Modifier.weight(1f))
        Text("⚠️", fontSize = 48.sp)
        Spacer(Modifier.height(20.dp))
        Text("Do not send to a hardware wallet.", color = PrimaryText, fontSize = 22.sp,
            fontWeight = FontWeight.ExtraBold, textAlign = TextAlign.Center)
        Spacer(Modifier.height(12.dp))
        Text("Do not send to an exchange.", color = PrimaryText, fontSize = 22.sp,
            fontWeight = FontWeight.ExtraBold, textAlign = TextAlign.Center)
        Spacer(Modifier.height(20.dp))
        Text(
            "Sweeping to a hardware wallet or exchange creates a permanent on-chain link between your Bitcoin and your Nostr identity. This cannot be undone.",
            color = SecondaryText, fontSize = 15.sp, textAlign = TextAlign.Center,
        )
        Spacer(Modifier.weight(1f))
        SweepSecondaryButton("Cancel", onCancel)
        Spacer(Modifier.height(12.dp))
        SweepPrimaryButton("I understand, continue", onContinue)
    }
}

// ── Warning page 2 ───────────────────────────────────────────────
@Composable
private fun SweepWarningPage2(onBack: () -> Unit, onContinue: () -> Unit) {
    Column(
        modifier = Modifier.fillMaxSize().padding(24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Spacer(Modifier.weight(1f))
        Text("🛡️", fontSize = 56.sp)
        Spacer(Modifier.height(24.dp))
        Text("NOT a hardware wallet.", color = ErrorRed, fontSize = 30.sp,
            fontWeight = FontWeight.Black, textAlign = TextAlign.Center)
        Spacer(Modifier.height(16.dp))
        Text("NOT an exchange.", color = ErrorRed, fontSize = 30.sp,
            fontWeight = FontWeight.Black, textAlign = TextAlign.Center)
        Spacer(Modifier.height(24.dp))
        Text(
            "If you sweep to a Ledger, Trezor, Coldcard, Coinbase, Kraken, or ANY custodial service, your Nostr npub is permanently tied to that wallet on the public blockchain. There is no way to reverse this.",
            color = SecondaryText, fontSize = 16.sp, fontWeight = FontWeight.SemiBold,
            textAlign = TextAlign.Center,
        )
        Spacer(Modifier.weight(1f))
        SweepSecondaryButton("Go Back", onBack)
        Spacer(Modifier.height(12.dp))
        SweepPrimaryButton("I will NOT send to a hardware wallet or exchange", onContinue)
    }
}

// ── Disclaimer (step 2) ──────────────────────────────────────────
@Composable
private fun SweepDisclaimerPage(
    balanceLoaded: Boolean,
    lookupFailed: Boolean,
    onRetry: () -> Unit,
    onBack: () -> Unit,
    onProceed: () -> Unit,
) {
    Column(modifier = Modifier.fillMaxSize()) {
        Column(
            modifier = Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(20.dp),
        ) {
            Column(
                modifier = Modifier.fillMaxWidth().padding(vertical = 24.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text("⚠️", fontSize = 56.sp)
                Spacer(Modifier.height(12.dp))
                Text("Important Security Warning", color = PrimaryText, fontSize = 22.sp,
                    fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
                Spacer(Modifier.height(6.dp))
                Text("Sweeping your wallet requires careful consideration",
                    color = SecondaryText, fontSize = 14.sp, textAlign = TextAlign.Center)
            }
            SweepWarningCard(
                title = "⛔ Do NOT Sweep to Cold Storage",
                description = "Never sweep your Bitcoin directly to a hardware wallet or cold storage address. Sweeping creates an on-chain transaction that is permanently visible to the network.",
                highlights = listOf(
                    "Your wallet address will be exposed on the blockchain",
                    "Cold wallets may not handle single sweeps correctly",
                    "This defeats the privacy purpose of the address",
                ),
                bg = ErrorRed.copy(alpha = 0.10f), border = ErrorRed.copy(alpha = 0.30f),
            )
            Spacer(Modifier.height(16.dp))
            SweepWarningCard(
                title = "⛔ Do NOT Sweep to KYC-Linked Wallets",
                description = "Never sweep your Bitcoin to an exchange, custodial wallet, or any service that has your personal information (KYC). This links your anonymous Bitcoin to your identity permanently.",
                highlights = listOf(
                    "Exchanges, banks, and centralized services have KYC",
                    "Exchanges can freeze, restrict, or seize your coins",
                    "Creates a permanent transaction record linking you to these coins",
                    "Future regulatory actions could affect your funds",
                ),
                bg = ErrorRed.copy(alpha = 0.10f), border = ErrorRed.copy(alpha = 0.30f),
            )
            Spacer(Modifier.height(16.dp))
            SweepWarningCard(
                title = "✅ Safe Sweep Destinations",
                description = "Only sweep to addresses that meet BOTH of these criteria:",
                highlights = listOf(
                    "Private self-custody address you control (not KYC-linked)",
                    "Another Nostr key you own that you've verified as a Taproot address",
                ),
                bg = SuccessGreen.copy(alpha = 0.078f), border = SuccessGreen.copy(alpha = 0.30f),
            )
            Spacer(Modifier.height(16.dp))
            SweepWarningCard(
                title = "🔒 Privacy Notice",
                description = "Sweeping your wallet reveals the entire balance on the blockchain at that moment. Consider the timing and implications for your privacy.",
                highlights = emptyList(),
                bg = InfoBlue.copy(alpha = 0.078f), border = InfoBlue.copy(alpha = 0.30f),
            )
        }
        HorizontalDivider(color = SecondaryText.copy(alpha = 0.2f))
        Column(modifier = Modifier.padding(20.dp)) {
            SweepSecondaryButton("Go Back", onBack)
            Spacer(Modifier.height(12.dp))
            if (lookupFailed) {
                SweepLookupFailed("Couldn't load your balance.", onRetry)
            } else {
                SweepPrimaryButton(
                    text = if (balanceLoaded) "I Understand – Proceed to Sweep" else "Loading Balance…",
                    onClick = onProceed,
                    enabled = balanceLoaded,
                )
            }
        }
    }
}

@Composable
private fun SweepWarningCard(
    title: String,
    description: String,
    highlights: List<String>,
    bg: Color,
    border: Color,
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .background(bg, RoundedCornerShape(10.dp))
            .border(BorderStroke(1.dp, border), RoundedCornerShape(10.dp))
            .padding(14.dp),
    ) {
        Text(title, color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.Bold)
        Spacer(Modifier.height(8.dp))
        Text(description, color = SecondaryText, fontSize = 13.sp)
        if (highlights.isNotEmpty()) {
            Spacer(Modifier.height(8.dp))
            highlights.forEach { h ->
                Row(modifier = Modifier.padding(vertical = 3.dp)) {
                    Text("•  ", color = SecondaryText, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                    Text(h, color = SecondaryText, fontSize = 12.sp)
                }
            }
        }
    }
}

// ── Sweep form (step 3) ──────────────────────────────────────────
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SweepForm(
    balance: Long?,
    utxoCount: Int,
    feeEstimates: SweepFeeEstimates?,
    busy: Boolean,
    error: String?,
    lookupFailed: Boolean,
    onRetry: () -> Unit,
    onSweep: (PendingSweep) -> Unit,
) {
    val colors = LocalNostrVaultColors.current
    var dest by remember { mutableStateOf("") }
    var tier by remember { mutableStateOf(SweepFeeTier.NORMAL) }
    // Sweep sends everything, so the button only opens a confirm step that
    // shows the amount and the full address.
    var pending by remember { mutableStateOf<PendingSweep?>(null) }

    val estimatedVsize = PendingSweep.estimatedVsize(utxoCount)
    // Null until the rates are known: no fee is shown or paid that nobody looked up.
    val currentRate = feeEstimates?.rate(tier)
    val estimatedFee = currentRate?.let { estimatedVsize * it }
    val sendAmount = estimatedFee?.let { ((balance ?: 0L) - it).coerceAtLeast(0L) }
    val invalidAddress = dest.isNotBlank() && BitcoinAddress.normalizedMainnet(dest) == null
    val sweepNow = currentRate?.let { PendingSweep.from(dest, balance, utxoCount, it) }
    val canSweep = !busy && sweepNow != null

    pending?.let { sweep ->
        AlertDialog(
            onDismissRequest = { pending = null },
            title = { Text("Send entire balance?") },
            text = {
                Column {
                    Text("About ${formatSats(sweep.amount)} to:", color = PrimaryText, fontSize = 14.sp)
                    Spacer(Modifier.height(8.dp))
                    Text(sweep.address, color = PrimaryText, fontSize = 13.sp, fontFamily = FontFamily.Monospace)
                    Spacer(Modifier.height(8.dp))
                    Text(
                        "Fee about ${formatSats(sweep.fee)} at ${sweep.feeRate} sat/vB. This cannot be undone.",
                        color = SecondaryText, fontSize = 13.sp,
                    )
                }
            },
            confirmButton = {
                TextButton(onClick = { pending = null; onSweep(sweep) }) {
                    Text("Send", color = ErrorRed, fontWeight = FontWeight.SemiBold)
                }
            },
            dismissButton = {
                TextButton(onClick = { pending = null }) { Text("Cancel") }
            },
        )
    }

    Column(
        modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(20.dp),
    ) {
        // Balance card
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .background(ZapOrange.copy(alpha = 0.10f), RoundedCornerShape(12.dp))
                .padding(16.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text("Available balance", color = SecondaryText, fontSize = 12.sp)
                Text(
                    text = balance?.let { formatSats(it) } ?: if (lookupFailed) "Not loaded" else "Loading…",
                    color = Color(0xFFFFBF4D), fontSize = 22.sp, fontWeight = FontWeight.Bold,
                    fontFamily = FontFamily.Monospace,
                )
            }
            Text("₿", fontSize = 30.sp, color = ZapOrange)
        }

        Spacer(Modifier.height(20.dp))
        Text("Destination address", color = SecondaryText, fontSize = 13.sp, fontWeight = FontWeight.Medium)
        Spacer(Modifier.height(6.dp))
        OutlinedTextField(
            value = dest,
            onValueChange = { dest = it },
            placeholder = { Text("bc1p…") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
            textStyle = androidx.compose.ui.text.TextStyle(fontFamily = FontFamily.Monospace, fontSize = 13.sp),
            colors = OutlinedTextFieldDefaults.colors(
                focusedTextColor = PrimaryText, unfocusedTextColor = PrimaryText,
                cursorColor = colors.primary, focusedBorderColor = colors.primary,
            ),
        )
        if (invalidAddress) {
            Spacer(Modifier.height(6.dp))
            Text("Not a valid Bitcoin mainnet address", color = ErrorRed, fontSize = 12.sp)
        }

        Spacer(Modifier.height(16.dp))
        Text("Fee rate", color = SecondaryText, fontSize = 13.sp, fontWeight = FontWeight.Medium)
        Spacer(Modifier.height(8.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
            SweepFeeTier.entries.forEach { t ->
                val rate = feeEstimates?.rate(t)
                SweepFeeTierButton(
                    label = t.label,
                    rateLabel = rate?.let { "$it sat/vB" } ?: "–",
                    selected = tier == t,
                    modifier = Modifier.weight(1f),
                    onClick = { tier = t },
                )
            }
        }

        Spacer(Modifier.height(16.dp))
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .background(SecondaryText.copy(alpha = 0.06f), RoundedCornerShape(10.dp))
                .padding(14.dp),
        ) {
            SweepPreviewRow(
                label = currentRate?.let { "Fee ($it sat/vB × ~$estimatedVsize vB)" } ?: "Fee",
                value = estimatedFee?.let(::formatSats) ?: "–",
                color = SecondaryText,
            )
            HorizontalDivider(modifier = Modifier.padding(vertical = 8.dp), color = SecondaryText.copy(alpha = 0.15f))
            SweepPreviewRow(
                label = "You'll send",
                value = sendAmount?.let(::formatSats) ?: "–",
                color = if (sendAmount == null || sendAmount > PendingSweep.DUST_LIMIT) PrimaryText else ErrorRed,
            )
        }

        if (lookupFailed) {
            Spacer(Modifier.height(12.dp))
            SweepLookupFailed(if (balance == null) "Couldn't load your balance." else "Couldn't load the fee rates.", onRetry)
        }

        if (error != null) {
            Spacer(Modifier.height(12.dp))
            Text(error, color = ErrorRed, fontSize = 13.sp, modifier = Modifier
                .fillMaxWidth()
                .background(ErrorRed.copy(alpha = 0.078f), RoundedCornerShape(8.dp))
                .padding(10.dp))
        }

        Spacer(Modifier.height(16.dp))
        Button(
            onClick = { pending = sweepNow },
            enabled = canSweep,
            colors = ButtonDefaults.buttonColors(containerColor = ZapOrange),
            modifier = Modifier.fillMaxWidth().height(50.dp),
        ) { Text(if (busy) "Broadcasting…" else "Sweep", fontWeight = FontWeight.SemiBold) }

        if (busy) {
            Spacer(Modifier.height(8.dp))
            Text("Stay on this page until it's sent.", color = SecondaryText, fontSize = 12.sp,
                modifier = Modifier.fillMaxWidth(), textAlign = TextAlign.Center)
        }

        if (sendAmount != null && sendAmount in 1..PendingSweep.DUST_LIMIT) {
            Spacer(Modifier.height(8.dp))
            Text("Insufficient funds after fees", color = SecondaryText, fontSize = 12.sp,
                modifier = Modifier.fillMaxWidth(), textAlign = TextAlign.Center)
        }
    }
}

@Composable
private fun SweepFeeTierButton(
    label: String,
    rateLabel: String,
    selected: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    Column(
        modifier = modifier
            .background(if (selected) ZapOrange else SecondaryText.copy(alpha = 0.1f), RoundedCornerShape(8.dp))
            .clickable(onClick = onClick)
            .padding(vertical = 8.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(label, color = if (selected) Color.White else SecondaryText, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
        Text(rateLabel, color = if (selected) Color.White.copy(alpha = 0.8f) else SecondaryText, fontSize = 10.sp)
    }
}

@Composable
private fun SweepPreviewRow(label: String, value: String, color: Color) {
    Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(label, color = SecondaryText, fontSize = 13.sp, modifier = Modifier.weight(1f))
        Text(value, color = color, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, fontFamily = FontFamily.Monospace)
    }
}

// ── Success ──────────────────────────────────────────────────────
@Composable
private fun SweepSuccessView(success: SweepSuccess) {
    val uriHandler = LocalUriHandler.current
    Column(
        modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Spacer(Modifier.height(24.dp))
        Text("✅", fontSize = 56.sp)
        Spacer(Modifier.height(12.dp))
        Text("Swept!", color = PrimaryText, fontSize = 24.sp, fontWeight = FontWeight.Bold)
        Spacer(Modifier.height(20.dp))
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .background(SecondaryText.copy(alpha = 0.06f), RoundedCornerShape(10.dp))
                .padding(14.dp),
        ) {
            SweepPreviewRow("Sent", formatSats(success.amount), PrimaryText)
            Spacer(Modifier.height(6.dp))
            SweepPreviewRow("Fee paid", formatSats(success.fee), SecondaryText)
        }
        Spacer(Modifier.height(20.dp))
        Text("Transaction ID", color = SecondaryText, fontSize = 12.sp)
        Spacer(Modifier.height(4.dp))
        Text(success.txid, color = SecondaryText, fontSize = 11.sp, fontFamily = FontFamily.Monospace,
            textAlign = TextAlign.Center)
        Spacer(Modifier.height(16.dp))
        TextButton(onClick = { runCatching { uriHandler.openUri("https://mempool.space/tx/${success.txid}") } }) {
            Text("View on mempool ↗", color = LocalNostrVaultColors.current.primaryText, fontWeight = FontWeight.Medium)
        }
    }
}

/** A lookup failed: says which, with a way to ask again. */
@Composable
private fun SweepLookupFailed(what: String, onRetry: () -> Unit) {
    Text(
        "$what Check your connection.",
        color = ErrorRed, fontSize = 13.sp, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth(),
    )
    Spacer(Modifier.height(12.dp))
    SweepPrimaryButton("Try again", onRetry)
}

// ── Shared buttons ───────────────────────────────────────────────
@Composable
private fun SweepPrimaryButton(text: String, onClick: () -> Unit, enabled: Boolean = true) {
    Button(
        onClick = onClick,
        enabled = enabled,
        colors = ButtonDefaults.buttonColors(containerColor = ZapOrange, disabledContainerColor = SecondaryText.copy(alpha = 0.3f)),
        modifier = Modifier.fillMaxWidth().height(50.dp),
    ) { Text(text, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center) }
}

@Composable
private fun SweepSecondaryButton(text: String, onClick: () -> Unit) {
    Button(
        onClick = onClick,
        colors = ButtonDefaults.buttonColors(containerColor = SecondaryText.copy(alpha = 0.25f)),
        modifier = Modifier.fillMaxWidth().height(50.dp),
    ) { Text(text, fontWeight = FontWeight.SemiBold, color = PrimaryText) }
}
