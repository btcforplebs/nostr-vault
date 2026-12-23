package com.nostrvault.fips

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.NetworkCapabilities
import java.net.Inet6Address
import java.net.InetAddress
import javax.net.SocketFactory

/**
 * FIPS Node's tunnel, told apart from any other VPN by what Android says about its network, never by its name or
 * by an fd… address alone: a WireGuard tunnel or a router's LAN may hold one too.
 *
 * FIPS Node (fips-android `FipsVpnService`) gives its tunnel its own address as an fd…/128 and one mesh route,
 * fd00::/8. On a network without IPv6 it adds host routes to two addresses that Android and Chromium test for IPv6
 * with ([PROBES]); those two are the only extra routes allowed. It never routes IPv4.
 *
 * Another VPN set up with exactly those addresses and routes can't be told apart: Android doesn't say which app
 * owns a VPN.
 */
object MeshTunnel {
    /** An address or a route: [address]/[bits]. */
    data class Prefix(val address: InetAddress, val bits: Int)

    private val MESH = Prefix(InetAddress.getByName("fd00::"), 8)
    private val PROBES = setOf(
        Prefix(InetAddress.getByName("2000::"), 128),
        Prefix(InetAddress.getByName("2001:4860:4860::8888"), 128),
    )

    /** Whether a VPN with these [addresses] and [routes] is FIPS Node's. */
    fun isFipsNode(addresses: List<Prefix>, routes: List<Prefix>): Boolean =
        addresses.any { it.bits == 128 && MeshPortRoute.isFipsAddress(it.address) } &&
            MESH in routes &&
            routes.all { it == MESH || it in PROBES || (it.address is Inet6Address && it.bits == 128 && it in addresses) }

    /**
     * Sockets bound to FIPS Node's network, or null while it isn't up. Bound to that network, a socket fails once
     * the tunnel is gone; it never falls back to another route.
     */
    @Suppress("DEPRECATION") // allNetworks: a one-time look, right before the dial.
    fun find(context: Context): SocketFactory? = try {
        val cm = context.getSystemService(ConnectivityManager::class.java)
        cm?.allNetworks?.firstOrNull { network ->
            cm.getNetworkCapabilities(network)?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true &&
                cm.getLinkProperties(network)?.let { isFipsNode(addressesOf(it), routesOf(it)) } == true
        }?.socketFactory
    } catch (_: RuntimeException) {
        null
    }

    private fun addressesOf(link: LinkProperties) = link.linkAddresses.map { Prefix(it.address, it.prefixLength) }

    private fun routesOf(link: LinkProperties) =
        link.routes.map { it.destination }.map { Prefix(it.address, it.prefixLength) }
}
