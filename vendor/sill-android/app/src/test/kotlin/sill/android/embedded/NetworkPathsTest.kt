package sill.android.embedded

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NetworkPathsTest {
    @Test
    fun standaloneVpnPublishesOnlyFamiliesAndRebindsWhenUnderlayChanges() {
        val fixture = Fixture()
        val paths = fixture.paths
        paths.start()
        paths.defaultAvailable("vpn")
        paths.defaultCapabilities("vpn", isVpn = true, transports = 1)
        paths.defaultLink("vpn", "100.64.0.2/32 fd7a:115c:a1e0::2/128")
        paths.defaultBlocked("vpn", false)
        val first = fixture.events.last().vpn!!
        assertEquals(NetworkFamilies(ipv4 = true, ipv6 = true), first.families)

        paths.underlayAvailable("cellular")
        paths.underlayBlocked("cellular", false)
        paths.underlayLinkChanged("cellular")
        paths.underlayAvailable("wifi")
        paths.underlayBlocked("wifi", false)
        paths.underlayLost("cellular")

        val latest = fixture.events.last().vpn!!
        assertTrue(latest.revision > first.revision)
        assertEquals(first.families, latest.families)
        assertTrue(fixture.events.all { it.physicalLink == null })

        paths.finish()
        assertEquals(Event(null, null), fixture.events.last())
    }

    @Test
    fun staleOrBlockedEventsCannotRestoreNetworkAfterLossOrFinish() {
        val fixture = Fixture()
        val paths = fixture.paths
        paths.start()
        paths.defaultAvailable("old-wifi")
        paths.defaultAvailable("vpn")
        paths.defaultCapabilities("vpn", isVpn = true, transports = 1)
        paths.defaultLink("vpn", "100.64.0.2/32")
        paths.defaultBlocked("vpn", true)
        paths.defaultBlocked("old-wifi", false)
        paths.underlayAvailable("unavailable-cellular")
        paths.underlayBlocked("unavailable-cellular", true)
        paths.underlayLinkChanged("unavailable-cellular")
        assertEquals(listOf(Event(null, null)), fixture.events)

        paths.defaultBlocked("vpn", false)
        val allowed = fixture.events.last()
        paths.underlayLost("unavailable-cellular")
        paths.underlayBlocked("unavailable-cellular", false)
        paths.defaultLost("old-wifi")
        assertEquals(allowed, fixture.events.last())

        paths.finish()
        val finishedCount = fixture.events.size
        paths.defaultAvailable("late")
        paths.defaultCapabilities("late", isVpn = false, transports = 2)
        paths.defaultLink("late", "192.0.2.4/24")
        paths.defaultBlocked("late", false)
        paths.underlayBlocked("unavailable-cellular", false)
        assertEquals(finishedCount, fixture.events.size)
        assertNull(fixture.events.last().vpn)
        assertNull(fixture.events.last().physicalLink)
    }

    private data class Event(val physicalLink: String?, val vpn: VpnPath?)

    private class Fixture {
        val events = mutableListOf<Event>()
        val paths = NetworkPaths<String, String>(
            families = { NetworkFamilies(ipv4 = true, ipv6 = ':' in it) },
            publish = { link, vpn -> events.add(Event(link, vpn)) },
        )
    }
}
