package com.nostrvault

import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * "Has a wallet" is WalletStatus's answer (NWC or Cashu, D-W1/D-W2), not a
 * retyped `nwcURI` non-empty check: that check hid zaps from Cashu-only
 * accounts and showed bolts that then failed. Only the files that own or use
 * the NWC link itself may read it that way.
 */
class WalletGateGuardTest {
    private val allowed = listOf(
        "relay/HavenConfig.kt",
        "data/local/",
        "service/WalletStatus.kt",
        "service/NWCService.kt",
        "service/ZapSendService.kt", // zapPayerFor: the no-status fallback for tests
        "service/cashu/",
        "ui/screens/WalletScreen.kt",
        "ui/screens/wallet/",
        "ui/screens/setupwizard/",
        "ui/screens/dashboard/DashboardViewModelZaps.kt", // Given zaps come from the NWC wallet's own history
    )

    @Test
    fun noRetypedNwcLinkChecksOutsideTheWalletFiles() {
        val root = File("src/main/java/com/nostrvault")
        assertTrue("source root not found from ${File(".").absolutePath}", root.isDirectory)
        val check = Regex("""nwcURI\s*(\.isNullOrBlank\(\)|\.isNullOrEmpty\(\)|\?\.isNotBlank\(\)|\?\.isNotEmpty\(\)|!= null|== null)""")
        val hits = root.walkTopDown()
            .filter { it.isFile && it.extension == "kt" }
            .filter { f -> val rel = f.relativeTo(root).invariantSeparatorsPath; allowed.none { rel.startsWith(it) } }
            .flatMap { f ->
                f.readLines().withIndex()
                    .filter { (_, line) -> check.containsMatchIn(line) }
                    .map { (i, _) -> "${f.path}:${i + 1}" }
            }
            .toList()
        assertTrue("Read WalletStatus (hasWallet / hasNWC / payer / canZap) instead of checking nwcURI:\n" + hits.joinToString("\n"), hits.isEmpty())
    }
}
