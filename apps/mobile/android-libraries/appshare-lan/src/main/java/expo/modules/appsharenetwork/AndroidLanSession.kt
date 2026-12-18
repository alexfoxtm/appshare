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
import expo.modules.appsharenetwork.LanSessionOpenError.Reason
import sill.protocol.DeviceIdentity
import java.net.Inet6Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.Socket

internal object AndroidLanSession {
  fun attempt(
    lease: AndroidLanBrowse.Browser.RouteLease,
    isCurrent: () -> Boolean,
    identityIfPresent: () -> DeviceIdentity?,
    wifiOnly: Boolean = false,
  ): LanSessionAttempt {
    val candidate = lease.candidate
    val selected = lease.saved
    if (!lease.isCurrent() ||
      candidate.macID != selected.macID || candidate.nodeID != selected.nodeID
    ) throw LanSessionOpenError(Reason.STALE)

    val interfaceName = candidate.interfaceName
    if (interfaceName.isEmpty() || candidate.port !in 1..65535 ||
      candidate.interfaceIndex != lease.interfaceIndex || candidate.door == LanDoor.PLAIN
    ) throw LanSessionOpenError(Reason.NO_PATH)
    val literal = LanDiscoverySeam.normalizedLinkLiteral(candidate.hostHint, interfaceName, allowLoopback = false)
      ?: throw LanSessionOpenError(Reason.NO_PATH)
    val bare = literal.substringBefore('%')
    val bytes = LanDiscoverySeam.parseIPv4(bare)
      ?: LanDiscoverySeam.parseIPv6Strict(bare) ?: throw LanSessionOpenError(Reason.NO_PATH)
    val address = if ('%' in literal) {
      Inet6Address.getByAddress(null, bytes, lease.interfaceIndex)
    } else {
      InetAddress.getByAddress(bytes)
    }
    val route = BoundRoute(lease.connectivity, lease.network, interfaceName, lease.interfaceIndex,
      InetSocketAddress(address, candidate.port), wifiOnly)
    if (!lease.isCurrent()) throw LanSessionOpenError(Reason.STALE)
    if (!route.isCurrent()) throw LanSessionOpenError(Reason.NO_PATH)
    return LanSessionAttempt(route, selected, { lease.isCurrent() && isCurrent() && lease.isCurrent() },
      identityIfPresent, observeRevocation = lease::observeRevocation)
  }

  fun pair(service: LanEnrollment.Service, pin: ByteArray?, identity: DeviceIdentity, deadline: Long,
           current: () -> Boolean): LanSessionAttempt {
    val hit = service.hit
    check(service.isCurrent && hit.interfaceKind == "wifi" && hit.door != LanDoor.PLAIN)
    val literal = hit.hostHint.substringBefore('%')
    val bytes = LanDiscoverySeam.parseIPv4(literal) ?: checkNotNull(LanDiscoverySeam.parseIPv6Strict(literal))
    val address = if ('%' in hit.hostHint) Inet6Address.getByAddress(null, bytes, service.index)
      else InetAddress.getByAddress(bytes)
    val route = BoundRoute(service.connectivity, service.network, hit.interfaceName, service.index,
      InetSocketAddress(address, hit.port), true)
    return LanSessionAttempt(route, null, { service.isCurrent && current() }, { identity },
      observeRevocation = service::watch, pairingPin = pin?.copyOf(), pairingUnpinned = pin == null,
      pairingDeadline = deadline)
  }

  private class BoundRoute(
    private val connectivity: ConnectivityManager,
    private val network: Network,
    private val interfaceName: String,
    private val interfaceIndex: Int,
    override val endpoint: InetSocketAddress,
    private val wifiOnly: Boolean,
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
        // Bound how long a silent peer can hold the socket open.
        LanKeepalive.tune { name, value ->
          Os.setsockoptInt(descriptor.fileDescriptor, OsConstants.IPPROTO_TCP, name, value)
        }
      }
    }

    override val path: HomePathFacts
      get() {
        val evidence = observed ?: return HomePathFacts.UNKNOWN
        return HomePathFacts.local(
          HomePathFacts.interfaceKind(if (evidence.wifi) "wifi" else "wiredEthernet"),
          evidence.sources
            .mapNotNull { it.address.hostAddress?.substringBefore('%') }
            .sorted()
            .firstOrNull(),
          endpoint.address.hostAddress?.substringBefore('%'),
        )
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
        if (wifiOnly && (!wifi || link.httpProxy != null || connectivity.activeNetwork != network ||
            capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI_AWARE))) return null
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
