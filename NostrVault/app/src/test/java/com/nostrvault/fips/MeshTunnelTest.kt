package com.nostrvault.fips

import com.nostrvault.fips.MeshTunnel.Prefix
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.InetAddress

/** Which VPN is FIPS Node's (fips-android FipsVpnService: fd…/128, fd00::/8, sometimes the two IPv6 probe routes;
 * Android lists a route for each of the tunnel's own addresses too). */
class MeshTunnelTest {
    private fun p(text: String) = text.split("/").let { Prefix(InetAddress.getByName(it[0]), it[1].toInt()) }
    private fun fips(addresses: String, routes: String) =
        MeshTunnel.isFipsNode(addresses.split(" ").map(::p), routes.split(" ").filter { it.isNotEmpty() }.map(::p))

    @Test fun fipsNodesTunnelIsOne() {
        assertTrue(fips("fd32:1::5/128", "fd00::/8"))
        val own = "fd32:1::5/128 10.255.255.254/32"
        assertTrue("as Android lists it", fips(own, "fd00::/8 $own"))
        assertTrue("on a network without IPv6", fips(own, "fd00::/8 2000::/128 2001:4860:4860::8888/128 $own"))
        assertTrue("its own address as a host route", fips("fd32:1::5/128", "fd00::/8 fd32:1::5/128"))
    }

    @Test fun aWireGuardStyleTunnelIsNot() {
        assertFalse("everything routed", fips("fd42:42:42::2/128 10.66.66.2/32", "::/0 0.0.0.0/0"))
        assertFalse("everything, and fd00::/8 by name", fips("fd42:42:42::2/128", "fd00::/8 ::/0"))
        assertFalse("its own subnet", fips("fd42:42:42::2/64", "fd42:42:42::/64"))
        assertFalse("a /64 address", fips("fd42:42:42::2/64", "fd00::/8"))
        assertFalse("another IPv6 range too", fips("fd42:42:42::2/128", "fd00::/8 2001:db8::/32"))
        assertFalse("another host route", fips("fd42:42:42::2/128", "fd00::/8 2001:db8::1/128"))
        assertFalse("IPv4 traffic too", fips("fd42:42:42::2/128 10.66.66.2/32", "fd00::/8 0.0.0.0/0"))
    }

    @Test fun noWiderIPv4RouteIsAccepted() {
        val own = "fd32:1::5/128 10.255.255.254/32"
        for (route in listOf("0.0.0.0/0", "10.0.0.0/8", "10.255.255.0/24", "10.255.255.254/31", "10.255.255.253/32", "192.168.1.1/32")) {
            assertFalse(route, fips(own, "fd00::/8 $own $route"))
        }
        assertFalse("its own address, but a whole subnet", fips("fd32:1::5/128 10.0.0.2/24", "fd00::/8 10.0.0.2/24"))
        assertFalse("the same address without the /32", fips("fd32:1::5/128 10.0.0.2/24", "fd00::/8 10.0.0.2/32"))
    }

    @Test fun tailscaleAndAHalfSetUpTunnelAreNot() {
        assertFalse(fips("fd7a:115c:a1e0::7/128 100.64.0.7/32", "fd7a:115c:a1e0::/48 100.64.0.0/10"))
        assertFalse(fips("fd7a:115c:a1e0::7/128", "fd00::/8"))
        assertFalse("no route yet", fips("fd32:1::5/128", ""))
        assertFalse("no fd address", fips("10.0.0.2/32", "fd00::/8"))
    }
}
