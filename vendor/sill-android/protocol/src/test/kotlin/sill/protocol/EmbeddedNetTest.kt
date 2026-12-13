package sill.protocol

import java.io.File
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermission
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * Embedded routing, the loopback proof, and the account lifecycle. These stay on the JVM:
 * nothing here opens a tailnet socket or writes an identity outside a temp directory.
 */
class EmbeddedNetTest {
    @Test fun classifierBoundaries() {
        assertTrue(NetAddress.isTailnet("100.64.0.0"))
        assertTrue(NetAddress.isTailnet("100.127.255.255"))
        assertFalse(NetAddress.isTailnet("100.63.255.255"))
        assertFalse(NetAddress.isTailnet("100.128.0.1"))
        assertTrue(NetAddress.isTailnet("[fd7a:115c:a1e0::1]"))
        assertTrue(NetAddress.isTailnet("FD7A:115C:A1E0::1"))
        assertFalse(NetAddress.isTailnet("fd7a:115c:a1e1::1"))
        assertTrue(NetAddress.isTailnet("::ffff:100.64.0.1"))
        assertFalse(NetAddress.isTailnet("::ffff:100.128.0.1"))
        assertTrue(NetAddress.isMagicDns("Mac.TS.net."))
        assertTrue(NetAddress.isMagicDns("ts.net"))
        assertFalse(NetAddress.isMagicDns("notts.net"))
        assertTrue(NetAddress.isLoopback("127.0.0.1"))
        assertTrue(NetAddress.isLoopback("localhost"))
        assertTrue(NetAddress.isLoopback("[::1]"))
        assertTrue(NetAddress.isLoopback("::ffff:127.0.0.1"))
        assertFalse(NetAddress.allowsDirect("::ffff:100.64.0.1"))
        assertFalse(NetAddress.allowsDirect("mac.ts.net"))
        assertFalse(NetAddress.allowsDirect("100.64.1.2"))
        assertFalse(NetAddress.allowsDirect("192.168.1.9", listOf("100.64.0.8")))
        assertFalse(NetAddress.allowsDirect("office.local", listOf("::1")))
        assertTrue(NetAddress.allowsDirect("192.168.1.9"))
        assertTrue(NetAddress.lookup("mac.ts.net").isEmpty())
        assertTrue(NetAddress.lookup("100.64.1.2").isEmpty())
        assertTrue(NetAddress.lookup("127.0.0.1").isEmpty())
    }

    @Test fun routeNeverHandsATailnetHostToTheSystemDialer() {
        val online = listOf(NetPeer("node-a", "Kitchen", true), NetPeer("node-b", "Kitchen", false))
        val embedded = AppShareRoute.plan("mac.ts.net", emptyList(), "node-a", "running", online, false)
        assertEquals(Plan.EMBEDDED, embedded.plan)
        assertEquals("node-a", embedded.nodeId)
        val offline = AppShareRoute.plan("100.64.1.2", emptyList(), "node-b", "running", online, false)
        assertEquals(Plan.NO_PATH, offline.plan)
        assertEquals("node-b", offline.nodeId)
        val pin = AppShareRoute.plan("[fd7a:115c:a1e0::1]", emptyList(), null, "running", online, false)
        assertEquals(Plan.PIN, pin.plan)
        assertNull(pin.nodeId)
        val signedOut = AppShareRoute.plan("100.100.1.1", emptyList(), "node-a", "needsLogin", online, false)
        assertEquals(Plan.SIGN_IN, signedOut.plan)
        val revoked = AppShareRoute.plan("192.168.1.9", emptyList(), "node-a", "needsLogin", online, true)
        assertEquals(Plan.REVOKED, revoked.plan)
        val lan = AppShareRoute.plan("192.168.1.9", listOf("192.168.1.9"), "node-a", "running", online, false)
        assertEquals(Plan.DIRECT, lan.plan)
        assertNull(lan.nodeId)
        val none = AppShareRoute.plan("100.64.1.2", emptyList(), "missing", "running", emptyList(), false)
        assertEquals(Plan.NO_PATH, none.plan)
    }

    @Test fun savedPairingWithoutLocalAddressRequiresPinVerification() {
        val peer = NetPeer("node-a", "Mac Studio", true)
        val snapshot = AccountSnapshot("running", null, null, null, listOf(peer), null, false)
        assertEquals(DialPlan(Plan.PIN, null), AppShareRoute.pairedNetwork(null, snapshot))
        assertEquals(DialPlan(Plan.PIN, null), AppShareRoute.pairedNetwork("retired-node", snapshot))
        assertEquals(DialPlan(Plan.EMBEDDED, peer.id), AppShareRoute.pairedNetwork(peer.id, snapshot))
    }

    @Test fun savedPairingDoesNotReplaceAnOfflineKnownNodeOrProbeAfterRevocation() {
        val peers = listOf(NetPeer("node-old", "Mac Studio", false), NetPeer("node-new", "Mac Studio", true))
        val snapshot = AccountSnapshot("running", null, null, null, peers, null, false)
        assertEquals(DialPlan(Plan.NO_PATH, "node-old"), AppShareRoute.pairedNetwork("node-old", snapshot))
        val revoked = snapshot.copy(state = "needsLogin", remoteRevoked = true)
        assertEquals(DialPlan(Plan.REVOKED, null), AppShareRoute.pairedNetwork(null, revoked))
    }

    @Test fun bannersStayHonestAboutCancelAndOffline() {
        val login = AccountSnapshot("needsLogin", null, null, null, emptyList(), null, false)
        assertEquals("Sign-in wasn't finished. Try again.", login.banner(loginCancelled = true))
        assertEquals("Sign in to AppShare Network.", login.banner())
        assertEquals(
            "This AppShare sign-in was revoked. Sign in again.",
            login.copy(remoteRevoked = true).banner(loginCancelled = true),
        )
        assertEquals(
            "The phone is offline. The saved sign-in is unchanged.",
            AccountSnapshot("error", null, null, null, emptyList(), "offline", false).banner(),
        )
        assertEquals("Ada · home", AccountSnapshot("running", null, "Ada", "home", emptyList(), null, false).banner())
        assertFalse(AccountSnapshot("error", null, null, null, emptyList(), "offline", false).banner().contains("revoked"))
    }

    @Test fun officialLoginAndTokens() {
        assertTrue(OfficialLogin.allows("https://login.tailscale.com/a/abc_DEF-1"))
        assertTrue(OfficialLogin.allows("https://controlplane.tailscale.com/a/Z"))
        assertFalse(OfficialLogin.allows("http://login.tailscale.com/a/abc"))
        assertFalse(OfficialLogin.allows("https://login.tailscale.com/a/abc?x=1"))
        assertFalse(OfficialLogin.allows("https://login.tailscale.com/a/abc#x"))
        assertFalse(OfficialLogin.allows("https://user@login.tailscale.com/a/abc"))
        assertFalse(OfficialLogin.allows("https://evil.example/a/abc"))
        val proof = TokenProof.decode("ab".repeat(32))
        assertNotNull(proof)
        assertEquals(32, proof.size)
        assertEquals(0xab, proof[0].toInt() and 0xff)
        assertNull(TokenProof.decode(null))
        assertNull(TokenProof.decode("ab".repeat(31)))
        assertNull(TokenProof.decode("AB".repeat(32)))
        assertNull(TokenProof.decode("zz".repeat(32)))
        assertFalse(EmbeddedIds.isStable("n:1"))
        assertFalse(EmbeddedIds.isStable("has space"))
        assertTrue(EmbeddedIds.isStable("node-a"))
    }

    @Test fun preambleIsThirtyTwoBytesOnLoopbackOnly() {
        val server = ServerSocket()
        server.bind(InetSocketAddress(InetAddress.getByAddress(byteArrayOf(127, 0, 0, 1)), 0))
        server.use {
            val expected = ByteArray(32) { (it + 3).toByte() }
            val proof = expected.copyOf()
            val accepted = CountDownLatch(1)
            val got = ByteArray(32)
            Thread {
                val client = server.accept()
                client.use { sock ->
                    var n = 0
                    while (n < 32) {
                        val r = sock.getInputStream().read(got, n, 32 - n)
                        if (r < 0) break
                        n += r
                    }
                }
                accepted.countDown()
            }.start()
            val raw = LoopbackDial.open(server.localPort, proof, 2_000)
            raw.close()
            assertTrue(accepted.await(3, TimeUnit.SECONDS))
            assertContentEquals(expected, got)
            assertTrue(proof.all { it == 0.toByte() })
        }
    }

    @Test fun bridgePairingWritesThePreambleThenStopsWhenTheDoorCloses() {
        val server = ServerSocket()
        server.bind(InetSocketAddress(InetAddress.getByAddress(byteArrayOf(127, 0, 0, 1)), 0))
        server.use {
            val expected = ByteArray(32) { (it + 9).toByte() }
            val proof = expected.copyOf()
            val got = ByteArray(32)
            val accepted = CountDownLatch(1)
            Thread {
                val client = server.accept()
                client.use { sock ->
                    var n = 0
                    while (n < 32) {
                        val r = sock.getInputStream().read(got, n, 32 - n)
                        if (r < 0) break
                        n += r
                    }
                }
                accepted.countDown()
            }.start()
            val bridge = NetBridge(server.localPort, "h", proof)
            val link = PairLink(MacId.make(ByteArray(32) { 1 }), ByteArray(32) { 1 }, ByteArray(16) { 2 }, "Mac", 1, emptyList())
            var failed = false
            try {
                Pairing.pairWithLink(bridge, DeviceIdentity.generate(), "Phone", null, link)
            } catch (_: Exception) {
                failed = true
            }
            assertTrue(failed)
            assertTrue(accepted.await(3, TimeUnit.SECONDS))
            assertContentEquals(expected, got)
            assertTrue(proof.all { it == 0.toByte() })
        }
        var refused = false
        try {
            Pairing.pairWithLink("mac.ts.net", 1, DeviceIdentity.generate(), "Phone", null, PairLink("m", ByteArray(32), ByteArray(16), "Mac", 1, emptyList()))
        } catch (e: Exception) {
            refused = e.message == "no local path"
        }
        assertTrue(refused)
    }

    @Test fun savedTailnetHostIsDroppedAndLanIdentityKept() {
        val fp = ByteArray(32) { 4 }
        fun row(host: String, node: String?) = mapOf(
            "macID" to "mac-1",
            "name" to "Kitchen",
            "fingerprint" to B64u.encode(fp),
            "lastHost" to host,
            "lastPort" to 7455L,
            "nodeID" to node,
        )
        val lan = PairedMac.fromJson(row("192.168.1.20", "node-a"))
        assertNotNull(lan)
        assertEquals("192.168.1.20", lan.lastHost)
        assertEquals(7455, lan.lastPort)
        assertEquals("node-a", lan.nodeID)
        val tail = PairedMac.fromJson(row("mac.ts.net", "node-a"))
        assertNotNull(tail)
        assertNull(tail.lastHost)
        assertNull(tail.lastPort)
        assertEquals("node-a", tail.nodeID)
        val mapped = PairedMac.fromJson(row("::ffff:100.64.0.1", "bad id"))
        assertNotNull(mapped)
        assertNull(mapped.lastHost)
        assertNull(mapped.nodeID)
    }

    @Test fun dialRejectsABadTokenAndClosesTheHandle() {
        val calls = ArrayList<String>()
        val net = AppShareNet { request ->
            calls += request
            val op = (Json.parse(request) as Map<*, *>)["op"]
            when (op) {
                "dial" -> """{"ok":true,"handle":"h-1","port":9,"token":"${"AB".repeat(32)}"}"""
                else -> """{"ok":true}"""
            }
        }
        var code: String? = null
        try {
            net.dial("node-a")
        } catch (e: NetError) {
            code = e.code
        }
        assertEquals("no-path", code)
        assertTrue(calls.any { it.contains("\"op\":\"close\"") && it.contains("h-1") })
        calls.clear()
        val missing = AppShareNet { request ->
            calls += request
            """{"ok":true,"handle":"h-2","port":9}"""
        }
        try {
            missing.dial("node-a")
        } catch (e: NetError) {
            code = e.code
        }
        assertEquals("no-path", code)
        assertTrue(calls.any { it.contains("h-2") })
        calls.clear()
        val unstable = AppShareNet { request -> calls += request; """{"ok":true}""" }
        try {
            unstable.dial("not an id")
        } catch (e: NetError) {
            code = e.code
        }
        assertEquals("no-path", code)
        assertTrue(calls.none { it.contains("dial") })
    }

    @Test fun stopKeepsTheAccountAndLogoutNamesTheInstallation() {
        val calls = ArrayList<String>()
        val net = AppShareNet { request -> calls += request; """{"ok":true}""" }
        net.start("/data/appshare-net")
        assertTrue(calls.last().contains("\"op\":\"start\""))
        assertTrue(calls.last().contains("\"dir\":\"/data/appshare-net\""))
        assertTrue(calls.last().contains("\"role\":\"android\""))
        net.stop()
        assertEquals("""{"op":"stop"}""", calls.last())
        assertEquals("/data/appshare-net", net.dir)
        net.start("/data/appshare-net")
        assertTrue(calls.last().contains("\"dir\":\"/data/appshare-net\""))
        net.logout("/data/appshare-net", "android")
        val logout = Json.parse(calls.last()) as Map<*, *>
        assertEquals("logout", logout["op"])
        assertEquals("/data/appshare-net", logout["dir"])
        assertEquals("android", logout["role"])
        assertFalse(logout.containsKey("remoteRevoked"))
        assertNull(net.dir)
    }

    @Test fun statusDropsUnstablePeersAndDoesNotInventARevoke() {
        val net = AppShareNet {
            """{"ok":true,"state":"running","account":"Ada","tailnet":"home","peers":[{"id":"node-a","name":"appshare-mac-fixture","displayName":"Kitchen","online":true},{"id":"bad id","name":"Kitchen","online":true}],"remoteRevoked":false}"""
        }
        val status = net.status()
        assertEquals(listOf("node-a"), status.peers.map { it.id })
        assertEquals("Kitchen", status.peers.single().name)
        assertFalse(status.remoteRevoked)
        val omitted = AppShareNet { """{"ok":true,"state":"needsLogin"}""" }.status()
        assertEquals("needsLogin", omitted.state)
        assertFalse(omitted.remoteRevoked)
    }

    @Test fun freshForegroundStaysOffAndSignInRestartsAfterASignOut() {
        var enabled = false
        var signedIn = false
        var confirmations = 0
        val calls = java.util.concurrent.CopyOnWriteArrayList<String>()
        val logouts = java.util.concurrent.CopyOnWriteArrayList<AccountSnapshot>()
        val links = RecordingLinks(up = true)
        val controller = EmbeddedController(
            prepare = {},
            transport = { raw ->
                calls += raw
                when (Json.parseObject(raw.toByteArray())?.get("op")) {
                    "login" -> { signedIn = true; """{"ok":true}""" }
                    "logout" -> {
                        signedIn = false
                        confirmations++
                        """{"ok":true,"remoteRevoked":${confirmations == 1}}"""
                    }
                    "status" -> """{"ok":true,"state":"${if (signedIn) "running" else "needsLogin"}"}"""
                    else -> """{"ok":true}"""
                }
            },
            links = links,
            accountEnabled = { enabled },
            saveAccountEnabled = { enabled = it },
            displayName = "Fixture Fold",
            intervalMs = 60_000,
        )
        controller.onStatus = { if (it.failure == "signed-out" || it.failure == "remote-revocation-unconfirmed") logouts.add(it) }
        try {
            controller.foreground("/private/appshare")
            controller.dial("") // Barrier behind queued lifecycle operations.
            assertTrue(calls.isEmpty())
            assertEquals("stopped", controller.snapshot.state)
            controller.requestLogin()
            controller.dial("")
            assertEquals("running", controller.snapshot.state)
            assertTrue(enabled)
            assertTrue(calls.first().contains("\"displayName\":\"Fixture Fold\""))

            controller.logout()
            controller.foreground("/private/appshare")
            controller.dial("")
            assertEquals("stopped", controller.snapshot.state)
            assertFalse(enabled)
            assertTrue(logouts.single().remoteRevoked)
            assertEquals(1, calls.count { it.contains("\"op\":\"start\"") })

            controller.requestLogin()
            controller.dial("")
            assertEquals("running", controller.snapshot.state)
            assertEquals(2, calls.count { it.contains("\"op\":\"start\"") })
            controller.background()
            controller.foreground("/private/appshare")
            controller.dial("")
            assertEquals("running", controller.snapshot.state)
            assertEquals(3, calls.count { it.contains("\"op\":\"start\"") })

            controller.logout()
            controller.requestLogin() // The queued start must follow the logout, even without a foreground event.
            controller.dial("")
            assertFalse(logouts.last().remoteRevoked)
            assertEquals("running", controller.snapshot.state)
        } finally {
            controller.shutdown()
        }
    }

    @Test fun explicitRetryRecoversFailedStartupAndBrowserCancellationDoesNotEnableRestore() {
        var starts = 0
        var linksUp = false
        val browser = CountDownLatch(1)
        val controller = EmbeddedController(
            prepare = {},
            transport = { raw ->
                when (Json.parseObject(raw.toByteArray())?.get("op")) {
                    "start" -> { starts++; """{"ok":true}""" }
                    "status" -> """{"ok":true,"state":"needsLogin","authURL":"https://login.tailscale.com/a/fixture"}"""
                    else -> """{"ok":true}"""
                }
            },
            links = object : NodeLinks {
                override fun start() = linksUp
                override fun stop() = Unit
            },
            browserReturnGraceMs = 0,
            intervalMs = 60_000,
        )
        controller.onLoginUrl = { _, _ -> browser.countDown() }
        try {
            controller.foreground("/private/appshare")
            controller.requestLogin()
            controller.dial("")
            assertEquals("interfaces", controller.snapshot.failure)
            assertEquals(0, starts)
            linksUp = true
            controller.requestLogin()
            assertTrue(browser.await(3, TimeUnit.SECONDS))
            controller.browserReturned()
            controller.dial("")
            assertEquals("login-unfinished", controller.snapshot.failure)
            controller.foreground("/private/appshare")
            controller.dial("")
            assertEquals(1, starts)
        } finally {
            controller.shutdown()
        }
    }

    @Test fun reconnectWaitsForTheExactOnlinePeerAndKeepsRetryingWithJitter() {
        val peers = listOf(NetPeer("paired", "Known Mac", true), NetPeer("other", "Known Mac", true))
        val running = AccountSnapshot("running", null, null, null, peers, null, false)
        assertFalse(AppShareRoute.embeddedReady("paired", running.copy(state = "starting")))
        assertFalse(AppShareRoute.embeddedReady("paired", running.copy(peers = peers.drop(1))))
        assertTrue(AppShareRoute.embeddedReady("paired", running))
        assertEquals(listOf(1_000L, 2_000L, 4_000L, 8_000L) + List(6) { 15_000L },
            (1..10).map { AppShareRoute.reconnectDelay(it, 0.0) })
        assertEquals(12_000L, AppShareRoute.reconnectDelay(11, -1.0))
        assertEquals(18_000L, AppShareRoute.reconnectDelay(100, 1.0))
        assertEquals(800L, AppShareRoute.reconnectDelay(1, -10.0))
    }

    @Test fun directDialShortensOnlyForTheSavedOnlineEmbeddedPeer() {
        val peers = listOf(NetPeer("paired", "Known Mac", true), NetPeer("other", "Known Mac", true))
        val running = AccountSnapshot("running", null, null, null, peers, null, false)
        assertEquals(2_000, AppShareRoute.directDialTimeout("paired", running))
        assertEquals(4_000, AppShareRoute.directDialTimeout("paired", running, nearby = true))
        assertEquals(Tls.DIAL_TIMEOUT_MS, AppShareRoute.directDialTimeout("paired", running.copy(peers = peers.drop(1))))
        assertEquals(Tls.DIAL_TIMEOUT_MS, AppShareRoute.directDialTimeout("paired", running.copy(remoteRevoked = true)))
    }

    @Test fun deferredNetworkStartsAfterAnUnlistedLanRetryFails() {
        val stopped = AccountSnapshot("stopped", null, null, null, emptyList(), null, false)
        assertTrue(AppShareRoute.startDeferredNetworkAfterLanFailure(stopped, accountEnabled = true, nearby = false))
        assertFalse(AppShareRoute.startDeferredNetworkAfterLanFailure(stopped, accountEnabled = true, nearby = true))
        assertFalse(AppShareRoute.startDeferredNetworkAfterLanFailure(stopped, accountEnabled = false, nearby = false))
        assertFalse(AppShareRoute.startDeferredNetworkAfterLanFailure(stopped.copy(remoteRevoked = true),
            accountEnabled = true, nearby = false))
    }

    @Test fun onlyVerifiedReplacementClearsAnotherMacsNodeAlias() {
        val previous = PairedMac("old", "Current Mac", ByteArray(32) { 1 }, null, "192.0.2.4", 7455, "node-a")
        val replacement = PairedMac("new", "Current Mac", ByteArray(32) { 2 }, null, nodeID = "node-a")
        assertEquals("node-a", PairedMac.upsert(listOf(previous), replacement, verifiedNode = false).first().nodeID)
        val verified = PairedMac.upsert(listOf(previous), replacement, verifiedNode = true)
        assertNull(verified.first().nodeID)
        assertEquals("192.0.2.4", verified.first().lastHost)
        assertContentEquals(previous.fingerprint, verified.first().fingerprint)
        assertEquals("node-a", verified.last().nodeID)
    }

    @Test fun interfaceFailureDoesNotStartTheNode() {
        val calls = ArrayList<String>()
        val links = RecordingLinks(up = false)
        val controller = controller(calls, links)
        try {
            val snap = await(controller) { it.failure == "interfaces" }
            controller.foreground("/data/appshare-net")
            assertNotNull(snap())
            assertTrue(calls.none { it.contains("\"op\":\"start\"") })
            assertEquals(listOf("start", "stop"), links.events)
            assertFalse(controller.snapshot.remoteRevoked)
        } finally {
            controller.shutdown()
        }
    }

    @Test fun prepareFailureStopsLinksAndSkipsStart() {
        val calls = ArrayList<String>()
        val links = RecordingLinks(up = true)
        val controller = EmbeddedController(
            prepare = { throw IllegalStateException("missing") },
            transport = { calls += it; """{"ok":true}""" },
            links = links,
            intervalMs = 60_000,
            accountEnabled = { true },
        )
        try {
            val snap = await(controller) { it.failure == "unavailable" }
            controller.foreground("/data/appshare-net")
            assertNotNull(snap())
            assertTrue(calls.isEmpty())
            assertEquals(listOf("stop"), links.events)
        } finally {
            controller.shutdown()
        }
    }

    @Test fun backgroundStopsWithoutLogoutAndAStaleLoginUrlIsIgnored() {
        val calls = ArrayList<String>()
        val releaseStatus = CountDownLatch(1)
        val statusEntered = CountDownLatch(1)
        var statusCount = 0
        val links = RecordingLinks(up = true)
        val opened = ArrayList<String>()
        val controller = EmbeddedController(
            prepare = {},
            transport = { request ->
                calls += request
                val op = (Json.parse(request) as Map<*, *>)["op"]
                if (op == "status" && statusCount == 0) {
                    statusCount += 1
                    statusEntered.countDown()
                    assertTrue(releaseStatus.await(3, TimeUnit.SECONDS))
                    """{"ok":true,"state":"needsLogin","authURL":"https://login.tailscale.com/a/stale"}"""
                } else {
                    """{"ok":true,"state":"running","account":"Ada","tailnet":"home","peers":[]}"""
                }
            },
            links = links,
            intervalMs = 60_000,
            accountEnabled = { true },
        )
        controller.onLoginUrl = { url, _ -> opened += url }
        try {
            controller.foreground("/data/appshare-net")
            assertTrue(statusEntered.await(3, TimeUnit.SECONDS))
            controller.requestLogin()
            val stopped = await(controller) { it.state == "stopped" }
            controller.background()
            releaseStatus.countDown()
            assertNotNull(stopped())
            assertTrue(calls.any { it.contains("\"op\":\"stop\"") })
            assertTrue(calls.none { it.contains("\"op\":\"logout\"") })
            assertTrue(opened.isEmpty())
            Thread.sleep(100)
            assertTrue(opened.isEmpty())
        } finally {
            controller.shutdown()
        }
    }

    @Test fun offlineStatusAndLogoutDoNotClaimARemoteRevoke() {
        val calls = ArrayList<String>()
        var mode = "run"
        val links = RecordingLinks(up = true)
        val controller = EmbeddedController(
            prepare = {},
            transport = { request ->
                calls += request
                val op = (Json.parse(request) as Map<*, *>)["op"]
                when {
                    op == "logout" -> """{"ok":false,"error":"unavailable"}"""
                    mode == "fail" -> """{"ok":false,"error":"offline"}"""
                    else -> """{"ok":true,"state":"running","peers":[]}"""
                }
            },
            links = links,
            intervalMs = 60_000,
            accountEnabled = { true },
        )
        try {
            val running = await(controller) { it.state == "running" }
            controller.foreground("/data/appshare-net")
            assertNotNull(running())
            mode = "fail"
            val offline = await(controller) { it.failure == "offline" }
            controller.pollNow()
            val snap = offline()
            assertNotNull(snap)
            assertEquals("error", snap.state)
            assertFalse(snap.remoteRevoked)
            val signedOut = await(controller) { it.failure == "logout-state" && it.state == "error" && it.account == null }
            controller.logout()
            val out = signedOut()
            assertNotNull(out)
            assertFalse(out.remoteRevoked)
            val logout = calls.last { it.contains("\"op\":\"logout\"") }
            val body = Json.parse(logout) as Map<*, *>
            assertEquals("/data/appshare-net", body["dir"])
            assertEquals("android", body["role"])
            assertFalse(body.containsKey("remoteRevoked"))
        } finally {
            controller.shutdown()
        }
    }

    @Test fun lifecycleAndOwner() {
        assertEquals(Leave(false, false, false), EmbeddedLifecycle.leave(LeaveReason.CONFIG))
        assertEquals(Leave(true, false, false), EmbeddedLifecycle.leave(LeaveReason.AUTH))
        val background = EmbeddedLifecycle.leave(LeaveReason.BACKGROUND)
        assertTrue(background.releaseSession && background.stopNode && !background.logout)
        val owner = ProcessOwner()
        val first = Any()
        val second = Any()
        owner.attach(first)
        owner.detach(second)
        assertTrue(owner.isCurrent(first))
        owner.attach(second)
        assertFalse(owner.isCurrent(first))
        owner.detach(first)
        assertTrue(owner.isCurrent(second))
        val dir = NetDir.prepare(File(System.getProperty("java.io.tmpdir"), "appshare-net-test-" + System.nanoTime()))
        assertEquals("appshare-net", dir.name)
        assertTrue(dir.isDirectory)
        val perms = Files.getPosixFilePermissions(dir.toPath())
        assertEquals(
            setOf(PosixFilePermission.OWNER_READ, PosixFilePermission.OWNER_WRITE, PosixFilePermission.OWNER_EXECUTE),
            perms,
        )
        dir.delete()
        dir.parentFile?.delete()
    }

    private class RecordingLinks(private val up: Boolean) : NodeLinks {
        val events = ArrayList<String>()
        override fun start(): Boolean {
            events += "start"
            return up
        }
        override fun stop() {
            events += "stop"
        }
    }

    private fun controller(calls: ArrayList<String>, links: NodeLinks) = EmbeddedController(
        prepare = {},
        transport = { request ->
            calls += request
            """{"ok":true,"state":"running","peers":[]}"""
        },
        links = links,
        intervalMs = 60_000,
        accountEnabled = { true },
    )

    private fun await(controller: EmbeddedController, ready: (AccountSnapshot) -> Boolean): () -> AccountSnapshot? {
        val latch = CountDownLatch(1)
        var seen: AccountSnapshot? = null
        controller.onStatus = { snap ->
            if (seen == null && ready(snap)) {
                seen = snap
                latch.countDown()
            }
        }
        return {
            if (!latch.await(3, TimeUnit.SECONDS)) null else seen
        }
    }
}
