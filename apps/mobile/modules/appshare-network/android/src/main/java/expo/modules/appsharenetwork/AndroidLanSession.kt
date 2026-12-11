package expo.modules.appsharenetwork

import android.net.ConnectivityManager
import android.net.LinkAddress
import android.net.Network
import android.net.NetworkCapabilities
import android.net.RouteInfo
import android.os.Build
import android.os.ParcelFileDescriptor
import android.system.Os
import android.system.OsConstants
import sill.protocol.DeviceIdentity
import sill.protocol.PairedMac
import java.net.Inet6Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.Socket

internal object AndroidLanSession {
  /**
   * The Network and interface must come from the same observation as the
   * candidate. Keep the store read and generation check safe off the UI thread.
   */
  fun attempt(
    connectivity: ConnectivityManager,
    network: Network,
    candidate: LanMatchedCandidate,
    selected: PairedMac,
    readSaved: () -> PairedMac?,
    isCurrent: () -> Boolean,
    identityIfPresent: () -> DeviceIdentity?,
  ): LanSessionAttempt? {
    if (Build.VERSION.SDK_INT < 29 || !isCurrent() || candidate.door == LanDoor.PLAIN ||
      candidate.macID != selected.macID || candidate.nodeID != selected.nodeID) return null

    val interfaceName = candidate.interfaceName
    if (interfaceName.isEmpty() || candidate.port !in 1..65535) return null
    val literal = LanDiscoverySeam.normalizedLinkLiteral(candidate.hostHint, interfaceName, allowLoopback = false)
      ?: return null
    val observed = NetworkInterface.getByName(interfaceName)?.takeIf { it.index > 0 } ?: return null
    val bare = literal.substringBefore('%')
    if (":::" in bare || (bare.startsWith(':') && !bare.startsWith("::")) ||
      (bare.endsWith(':') && !bare.endsWith("::"))) return null
    val bytes = LanDiscoverySeam.parseIPv4(bare)
      ?: LanDiscoverySeam.parseIPv6Strict(bare) ?: return null
    val address = if ('%' in literal) {
      Inet6Address.getByAddress(null, bytes, observed.index)
    } else {
      InetAddress.getByAddress(bytes)
    }
    val route = BoundRoute(connectivity, network, interfaceName, observed.index,
      InetSocketAddress(address, candidate.port))
    if (!route.isCurrent()) return null
    return LanSessionAttempt(route, selected, readSaved, isCurrent, identityIfPresent)
  }

  private class BoundRoute(
    private val connectivity: ConnectivityManager,
    private val network: Network,
    private val interfaceName: String,
    private val interfaceIndex: Int,
    override val endpoint: InetSocketAddress,
  ) : LanSessionRoute {
    private val observed = readEvidence()

    override fun bind(socket: Socket) {
      network.bindSocket(socket)
      // Keep the dial on-link across route changes after the LinkProperties read.
      ParcelFileDescriptor.fromSocket(socket).use { descriptor ->
        if (endpoint.address is Inet6Address) {
          Os.setsockoptInt(descriptor.fileDescriptor, OsConstants.IPPROTO_IPV6, OsConstants.IPV6_UNICAST_HOPS, 1)
        } else {
          Os.setsockoptInt(descriptor.fileDescriptor, OsConstants.IPPROTO_IP, OsConstants.IP_TTL, 1)
        }
      }
    }

    override fun isCurrent(source: InetAddress?): Boolean {
      val original = observed ?: return false
      if (original != readEvidence()) return false
      return source == null || original.sources.any { it.address == source }
    }

    private fun readEvidence(): Evidence? {
      try {
        val capabilities = connectivity.getNetworkCapabilities(network) ?: return null
        val wifi = capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
        val ethernet = capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
        if (wifi == ethernet || capabilities.hasTransport(NetworkCapabilities.TRANSPORT_VPN) ||
          capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) ||
          !capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)) return null
        val link = connectivity.getLinkProperties(network) ?: return null
        if (link.interfaceName != interfaceName || NetworkInterface.getByName(interfaceName)?.index != interfaceIndex) {
          return null
        }
        val address = endpoint.address
        val matching = link.routes.filter { it.destination.contains(address) }
        val prefix = matching.maxOfOrNull { it.destination.prefixLength } ?: return null
        val best = matching.filter { it.destination.prefixLength == prefix }
        if (prefix == 0 || best.any {
            it.`interface` != interfaceName || it.hasGateway() ||
              (Build.VERSION.SDK_INT >= 33 && it.type != RouteInfo.RTN_UNICAST)
          }) return null
        val sources = link.linkAddresses.filter { local ->
          local.address != address && best.any {
            it.destination.contains(local.address)
          }
        }.toSet()
        if (sources.isEmpty() || link.linkAddresses.any { it.address == address }) return null
        return Evidence(wifi, best.toSet(), sources)
      } catch (_: Exception) {
        return null
      }
    }
  }

  private data class Evidence(val wifi: Boolean, val routes: Set<RouteInfo>, val sources: Set<LinkAddress>)
}
