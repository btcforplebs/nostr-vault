package com.nostrvault.fips

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import java.net.DatagramSocket
import java.net.InetAddress
import javax.net.SocketFactory

/**
 * FIPS Node's tunnel, told apart from any other VPN by what Android says about its network, never by its name or
 * by an fd… address alone: a WireGuard tunnel or a router's LAN may hold one too.
 *
 * FIPS Node (fips-android `FipsVpnService`) gives its tunnel its own address as an fd…/128 and one mesh route,
 * fd00::/8. On a network without IPv6 it adds host routes to two addresses that Android and Chromium test for IPv6
 * with ([PROBES]); those two are the only extra routes it asks for. Android itself lists one more for each of the
 * tunnel's own addresses, also for the placeholder IPv4 one (10.255.255.254/32) that keeps IPv4 off the tunnel.
 *
 * Another VPN set up with exactly those addresses and routes can't be told apart: Android doesn't say which app
 * owns a VPN.
 */
object MeshTunnel {
    /** An address or a route: [address]/[bits]. */
    data class Prefix(val address: InetAddress, val bits: Int)

    /** FIPS Node's network, for sockets that go through it or fail; they never fall back to another route. */
    interface Link {
        val sockets: SocketFactory
        /** Puts [socket] on that network; throws once the network is gone. */
        fun bind(socket: DatagramSocket)
    }

    private data class OnNetwork(private val network: Network) : Link {
        override val sockets: SocketFactory get() = network.socketFactory
        override fun bind(socket: DatagramSocket) = network.bindSocket(socket)
    }

    private val MESH = Prefix(InetAddress.getByName("fd00::"), 8)
    private val PROBES = setOf(
        Prefix(InetAddress.getByName("2000::"), 128),
        Prefix(InetAddress.getByName("2001:4860:4860::8888"), 128),
    )

    /** Whether a VPN with these [addresses] and [routes] is FIPS Node's. */
    fun isFipsNode(addresses: List<Prefix>, routes: List<Prefix>): Boolean =
        addresses.any { it.bits == 128 && MeshPortRoute.isFipsAddress(it.address) } &&
            MESH in routes &&
            routes.all { it == MESH || it in PROBES || (it.isOneHost && it in addresses) }

    private val Prefix.isOneHost get() = bits == address.address.size * 8

    /** FIPS Node's network, or null while it isn't up. */
    @Suppress("DEPRECATION") // allNetworks: a one-time look, right before the dial.
    fun find(context: Context): Link? = try {
        val cm = context.getSystemService(ConnectivityManager::class.java)
        cm?.allNetworks?.firstOrNull { network ->
            cm.getNetworkCapabilities(network)?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true &&
                cm.getLinkProperties(network)?.let { isFipsNode(addressesOf(it), routesOf(it)) } == true
        }?.let(::OnNetwork)
    } catch (_: RuntimeException) {
        null
    }

    private fun addressesOf(link: LinkProperties) = link.linkAddresses.map { Prefix(it.address, it.prefixLength) }

    private fun routesOf(link: LinkProperties) =
        link.routes.map { it.destination }.map { Prefix(it.address, it.prefixLength) }
}
