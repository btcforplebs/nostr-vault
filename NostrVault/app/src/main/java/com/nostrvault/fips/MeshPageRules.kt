package com.nostrvault.fips

/**
 * When a page in the browser may open a `.fips` site (iOS/Mac: `MeshPageRules.swift`). A request to a mesh site
 * carries this device's mesh key, which the owner's own devices trust, so a page must never send one by itself.
 */
object MeshPageRules {
    /** What to do with a page's move to a mesh site. */
    enum class Verdict {
        Open,
        /** Ask the reader first, natively. */
        Ask,
        /** One of the owner's own devices on a port other than 80: only a typed address opens it. */
        MustType,
        Drop,
    }

    /**
     * [from] is the page on screen: a site URL, a web page, or null for none. The same npub and port moves freely.
     * Anything else needs a real touch ([touched]: a script, a refresh or a redirect has none), and then the
     * reader's yes, as a page can fake a tap inside a touch. No yes opens another port of [ownDevices].
     */
    fun verdict(to: String, from: String?, touched: Boolean, ownDevices: Set<String>): Verdict = when {
        FipsUrl.sameSite(from, to) -> Verdict.Open
        !touched -> Verdict.Drop
        needsTyping(to, ownDevices) -> Verdict.MustType
        else -> Verdict.Ask
    }

    /** A port other than 80 on one of the owner's own devices ([MeshEnginePlan.everyOwnDevice]). */
    fun needsTyping(site: String, ownDevices: Set<String>): Boolean =
        FipsUrl.portOf(site) != FipsUrl.MESH_PORT && FipsUrl.meshNpub(site) in ownDevices

    /**
     * Whether the app itself may open [site] (a link outside the browser, a yes, the address bar). [typed] is the last site the reader
     * typed, which covers that whole site; [saved] is the saved site they tapped just now, which covers that exact address only.
     */
    fun opens(site: String, typed: String?, ownDevices: Set<String>, saved: String? = null): Boolean =
        !needsTyping(site, ownDevices) || FipsUrl.sameSite(typed, site) || saved == site

    /** What a link to such a port says ([MeshPage.TypeAddress] is its title, and the page for a link from outside the browser). */
    fun mustType(site: String): String =
        "${shown(site)} is one of your own devices, on a port other than 80. Links can't open it. Type the address in the bar above."

    /** The question's words for [site]. */
    fun question(site: String): String =
        "This page wants to open ${shown(site)}. The site will see this device's mesh key."

    /** `npub1abcdefg…wxyz12.fips/path`: short enough to read, both ends of the key kept. */
    fun shown(site: String): String {
        val npub = FipsUrl.meshNpub(site) ?: return site
        val rest = site.substringAfter("$npub.fips").let { if (it == "/") "" else it }
        val short = "${npub.take(12)}…${npub.takeLast(6)}.fips"
        return short + if (rest.length > MAX_REST) rest.take(MAX_REST) + "…" else rest
    }

    private const val MAX_REST = 60
}
