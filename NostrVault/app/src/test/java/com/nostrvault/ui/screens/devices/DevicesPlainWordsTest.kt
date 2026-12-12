package com.nostrvault.ui.screens.devices

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Devices flow §4: no jargon in the page's labels, one page in Settings, and the old routes kept as redirects. Reads
 * the string literals of every file under ui/screens/devices (comments are skipped).
 */
class DevicesPlainWordsTest {
    private fun main(rel: String): File =
        listOf("src/main/java/com/nostrvault/$rel", "app/src/main/java/com/nostrvault/$rel").map(::File).first { it.exists() }

    private fun literals(file: File): List<String> =
        file.readLines().filterNot { it.trimStart().let { l -> l.startsWith("//") || l.startsWith("*") || l.startsWith("/**") } }
            .flatMap { line -> Regex("\"((?:[^\"\\\\]|\\\\.)*)\"").findAll(line).map { it.groupValues[1] }.toList() }

    @Test
    /** The page's own name, Vault Mesh (Logen, #3572), is the one allowed use of the word. */
    fun `no jargon in the device pages' words`() {
        val banned = listOf("Mesh", "mesh", "npub", "FIPS", "Mobile vault", "Desktop Vault", "desktop Vault", "Sync now", "In reach", "seed", "Finder", "Middle server", "NIP-")
        val files = main("ui/screens/devices/DevicesScreen.kt").parentFile.listFiles()!!.filter { it.name.endsWith(".kt") }
        assertTrue(files.size >= 10)
        val hits = files.flatMap { f ->
            literals(f).filter { lit -> banned.any { lit.replace("Vault Mesh", "").contains(it) } && !lit.startsWith("wss://") && !lit.contains("\$") }
                .map { "${f.name}: $it" }
        }
        assertEquals(emptyList<String>(), hits)
    }

    @Test
    fun `the old pages are gone and their routes redirect`() {
        for (gone in listOf("ui/screens/settings/fipsmesh/FipsMeshScreen.kt", "ui/screens/settings/desktopvaults/DesktopVaultsScreen.kt")) {
            assertFalse(gone, File("src/main/java/com/nostrvault/$gone").exists() || File("app/src/main/java/com/nostrvault/$gone").exists())
        }
        val routes = main("ui/navigation/SettingsRoutes.kt").readText()
        for (old in listOf("YourDevices", "MeshSettings", "DesktopVaults", "FipsMeshAdvanced", "FipsMeshDevice", "DesktopVaultDetail")) {
            assertTrue("$old has no redirect", routes.contains("redirect(navController, Screen.$old.route)"))
        }
    }

    @Test
    fun `this device's ID copy is in More options, and the page has one Add a device`() {
        assertTrue(main("ui/screens/devices/DevicesMoreOptions.kt").readText().contains("Text(\"Copy\")"))
        val page = main("ui/screens/devices/DevicesScreen.kt").readText()
        assertEquals(1, Regex("Text\\(DevicesRules.ADD\\)").findAll(page).count())
        assertFalse(page.contains("fipsmesh://"))
    }
}
