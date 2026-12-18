package sill.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.AccountSnapshot
import sill.protocol.AppShareRoute
import sill.protocol.Goodbye
import sill.protocol.NetPeer
import sill.protocol.Plan
import sill.protocol.Target
import sill.protocol.Tls

class DiscoveryRetryTest {
    private val found = FoundMac("Mac", "192.0.2.2", 7455, Door.PAIRING_REQUIRED, null)
    private val fresh = Target(found.host, found.port, byteArrayOf(1))

    @Test fun resumeGraceKeepsTheAddressResolvedAfterForegrounding() {
        val plan = requireNotNull(DiscoveryRetry.planLanResume(
            autoHold = false, userEnded = false, goodbyeReason = null, fresh = fresh, attempt = 0,
        ))
        assertEquals(fresh, plan.target)
        assertFalse(plan.refreshDiscovery)
    }

    @Test fun missingResumeRouteKeepsRetryArmedEvenIfTheSavedDialFails() {
        val plan = requireNotNull(DiscoveryRetry.planLanResume(
            autoHold = false, userEnded = false, goodbyeReason = null, fresh = null, attempt = 0,
        ))
        assertTrue(plan.refreshDiscovery)
        assertNull(plan.target)
        assertEquals(1, plan.attempt)
        val later = requireNotNull(DiscoveryRetry.planLanResume(
            autoHold = false, userEnded = false, goodbyeReason = null, fresh = null, attempt = 3,
        ))
        assertEquals(3, later.attempt)
    }

    @Test fun resumeGracePreservesTheListedLanTlsBudget() {
        val plan = requireNotNull(DiscoveryRetry.planLanResume(
            autoHold = false, userEnded = false, goodbyeReason = null, fresh = fresh, attempt = 0,
        ))
        val listed = DiscoveryRetry.isListed(requireNotNull(plan.target), found.takeUnless { plan.refreshDiscovery })
        val net = AccountSnapshot("running", null, null, null, listOf(NetPeer("paired", "Mac", true)), null, false)
        assertEquals(4_000, AppShareRoute.directDialTimeout("paired", net, nearby = listed))
    }

    @Test fun failedDeferredNetworkReturnsToTheWantedLanRetry() {
        for (state in listOf("needsLogin", "needsApproval", "error", "stopped")) {
            assertTrue(DiscoveryRetry.retryLanAfterNetworkFailure(attempt = 2, wanted = true, accountState = state))
        }
        assertFalse(DiscoveryRetry.retryLanAfterNetworkFailure(attempt = 2, wanted = true, accountState = "starting"))
        assertFalse(DiscoveryRetry.retryLanAfterNetworkFailure(attempt = 2, wanted = false, accountState = "error"))
    }

    @Test fun pinLookupMissPreservesTheLanRetryAttempt() {
        val attempt = DiscoveryRetry.attemptDuringPinLookup(attempt = 2, retry = true)
        assertEquals(2, attempt)
        assertTrue(DiscoveryRetry.retryLanAfterNetworkFailure(attempt, wanted = true))
        assertFalse(DiscoveryRetry.retryLanAfterNetworkFailure(attempt, wanted = false))
        assertEquals(0, DiscoveryRetry.attemptDuringPinLookup(attempt = 2, retry = false))
    }

    @Test fun signInAndRevokedHoldTheLanRetryWhileDirectAndNoPathRearmIt() {
        assertEquals(DiscoveryRetry.SavedRouteRetry.HOLD, DiscoveryRetry.savedRouteRetry(Plan.SIGN_IN, retry = true))
        assertEquals(DiscoveryRetry.SavedRouteRetry.HOLD, DiscoveryRetry.savedRouteRetry(Plan.REVOKED, retry = true))
        assertEquals(DiscoveryRetry.SavedRouteRetry.REARM, DiscoveryRetry.savedRouteRetry(Plan.DIRECT, retry = true))
        assertEquals(DiscoveryRetry.SavedRouteRetry.REARM, DiscoveryRetry.savedRouteRetry(Plan.NO_PATH, retry = true))
        assertNull(DiscoveryRetry.savedRouteRetry(Plan.SIGN_IN, retry = false))
        assertNull(DiscoveryRetry.savedRouteRetry(Plan.DIRECT, retry = false))
        assertNull(DiscoveryRetry.savedRouteRetry(Plan.EMBEDDED, retry = true))
        assertNull(DiscoveryRetry.savedRouteRetry(Plan.PIN, retry = true))
    }

    @Test fun runningSnapshotRoutesWhenTheDialIsFreeAndStartingYieldsAfterTheDialTimeout() {
        val deadline = DiscoveryRetry.PENDING_NETWORK_DEADLINE_MS
        assertEquals(Tls.DIAL_TIMEOUT_MS.toLong(), deadline)
        assertEquals(
            DiscoveryRetry.PendingNetworkDial.ROUTE,
            DiscoveryRetry.pendingNetworkDial("running", retry = true, wanted = true, attempt = 2, waitedMillis = 0),
        )
        assertEquals(
            DiscoveryRetry.PendingNetworkDial.DROP,
            DiscoveryRetry.pendingNetworkDial("running", retry = true, wanted = false, attempt = 2, waitedMillis = deadline),
        )
        assertEquals(
            DiscoveryRetry.PendingNetworkDial.WAIT,
            DiscoveryRetry.pendingNetworkDial("starting", retry = true, wanted = true, attempt = 2, waitedMillis = deadline - 1),
        )
        assertEquals(
            DiscoveryRetry.PendingNetworkDial.LAN_RETRY,
            DiscoveryRetry.pendingNetworkDial("starting", retry = true, wanted = true, attempt = 2, waitedMillis = deadline),
        )
        assertEquals(
            DiscoveryRetry.PendingNetworkDial.EXPIRED,
            DiscoveryRetry.pendingNetworkDial("starting", retry = true, wanted = false, attempt = 2, waitedMillis = deadline),
        )
        assertEquals(
            DiscoveryRetry.PendingNetworkDial.LAN_RETRY,
            DiscoveryRetry.pendingNetworkDial("needsLogin", retry = true, wanted = true, attempt = 2, waitedMillis = 0),
        )
    }

    @Test fun firstTapPendingExpiresAtTheDialTimeoutInsteadOfWaitingForever() {
        val deadline = DiscoveryRetry.PENDING_NETWORK_DEADLINE_MS
        assertEquals(
            DiscoveryRetry.PendingNetworkDial.WAIT,
            DiscoveryRetry.pendingNetworkDial("starting", retry = false, wanted = false, attempt = 0, waitedMillis = deadline - 1),
        )
        assertEquals(
            DiscoveryRetry.PendingNetworkDial.EXPIRED,
            DiscoveryRetry.pendingNetworkDial("starting", retry = false, wanted = false, attempt = 0, waitedMillis = deadline),
        )
    }

    @Test fun signInPastTheDeadlineKeepsThePendingDial() {
        val deadline = DiscoveryRetry.PENDING_NETWORK_DEADLINE_MS
        assertEquals(
            DiscoveryRetry.PendingNetworkDial.WAIT,
            DiscoveryRetry.pendingNetworkDial("needsLogin", retry = false, wanted = false, attempt = 0, waitedMillis = deadline),
        )
        assertEquals(
            DiscoveryRetry.PendingNetworkDial.WAIT,
            DiscoveryRetry.pendingNetworkDial("needsApproval", retry = false, wanted = false, attempt = 0, waitedMillis = deadline),
        )
        assertEquals(
            DiscoveryRetry.PendingNetworkDial.ROUTE,
            DiscoveryRetry.pendingNetworkDial(
                "running", retry = false, wanted = false, attempt = 0, waitedMillis = deadline + 60_000,
            ),
        )
    }

    @Test fun needsLoginThenStartingThenRunningRoutes() {
        val deadline = DiscoveryRetry.PENDING_NETWORK_DEADLINE_MS
        val held = listOf(
            DiscoveryRetry.AccountBeat("needsLogin", deadline),
            DiscoveryRetry.AccountBeat("starting", deadline + 1_000),
            DiscoveryRetry.AccountBeat("running", deadline + 2_000),
        )
        assertEquals(
            DiscoveryRetry.PendingNetworkDial.ROUTE,
            DiscoveryRetry.pendingDialAfter(held, retry = false, wanted = false, attempt = 0),
        )
        assertEquals(
            DiscoveryRetry.PendingNetworkDial.ROUTE,
            DiscoveryRetry.pendingDialAfter(
                listOf(
                    DiscoveryRetry.AccountBeat("needsApproval", deadline),
                    DiscoveryRetry.AccountBeat("starting", deadline + 1_000),
                    DiscoveryRetry.AccountBeat("running", deadline + 2_000),
                ),
                retry = false, wanted = false, attempt = 0,
            ),
        )
        // The restarted window still gives up when starting never reaches running.
        assertEquals(
            DiscoveryRetry.PendingNetworkDial.EXPIRED,
            DiscoveryRetry.pendingDialAfter(
                listOf(
                    DiscoveryRetry.AccountBeat("needsLogin", deadline),
                    DiscoveryRetry.AccountBeat("starting", deadline + 1_000),
                    DiscoveryRetry.AccountBeat("starting", deadline + 1_000 + deadline),
                ),
                retry = false, wanted = false, attempt = 0,
            ),
        )
        assertEquals(
            DiscoveryRetry.PendingNetworkDial.EXPIRED,
            DiscoveryRetry.pendingDialAfter(
                listOf(DiscoveryRetry.AccountBeat("starting", deadline)),
                retry = false, wanted = false, attempt = 0,
            ),
        )
    }

    @Test fun signInHoldUsesTheAccountBannerAndAnUnfinishedSignInDrops() {
        val signingIn = AccountSnapshot("needsLogin", null, null, null, emptyList(), null, false)
        val banner = signingIn.banner(loginCancelled = false)
        assertEquals("Sign in to AppShare Network.", banner)
        assertEquals(DiscoveryRetry.PendingSignIn.HOLD, DiscoveryRetry.pendingSignIn("needsLogin", null, false))
        assertEquals(DiscoveryRetry.PendingSignIn.HOLD, DiscoveryRetry.pendingSignIn("needsApproval", null, false))
        val approval = AccountSnapshot("needsApproval", null, null, null, emptyList(), null, false)
        assertEquals("Approve this phone in Tailscale, then return here.", approval.banner())
        val abandoned = AccountSnapshot("needsLogin", null, null, null, emptyList(), "login-unfinished", false)
        assertEquals("Sign-in wasn't finished. Try again.", abandoned.banner(loginCancelled = true))
        assertEquals(
            DiscoveryRetry.PendingSignIn.ABANDON,
            DiscoveryRetry.pendingSignIn("needsLogin", "login-unfinished", false),
        )
        assertEquals(
            DiscoveryRetry.PendingSignIn.ABANDON,
            DiscoveryRetry.pendingSignIn("stopped", "login-unfinished", true),
        )
        assertEquals(DiscoveryRetry.PendingSignIn.NONE, DiscoveryRetry.pendingSignIn("starting", null, false))
        assertEquals(
            DiscoveryRetry.PendingNetworkDial.DROP,
            DiscoveryRetry.pendingDialAfter(
                listOf(DiscoveryRetry.AccountBeat("needsLogin", 1_000, failure = "login-unfinished")),
                retry = false, wanted = false, attempt = 0,
            ),
        )
    }

    @Test fun unwantedRetryPastTheDeadlineExpiresUnlessSignInIsStillOpen() {
        val deadline = DiscoveryRetry.PENDING_NETWORK_DEADLINE_MS
        assertEquals(
            DiscoveryRetry.PendingNetworkDial.EXPIRED,
            DiscoveryRetry.pendingNetworkDial("error", retry = true, wanted = false, attempt = 2, waitedMillis = deadline),
        )
        assertEquals(
            DiscoveryRetry.PendingNetworkDial.WAIT,
            DiscoveryRetry.pendingNetworkDial("needsLogin", retry = true, wanted = false, attempt = 2, waitedMillis = deadline),
        )
        assertEquals(
            DiscoveryRetry.PendingNetworkDial.LAN_RETRY,
            DiscoveryRetry.pendingNetworkDial("starting", retry = true, wanted = true, attempt = 2, waitedMillis = deadline),
        )
    }

    @Test fun retryWithoutAnAttemptExpiresAtTheDeadline() {
        val deadline = DiscoveryRetry.PENDING_NETWORK_DEADLINE_MS
        assertEquals(
            DiscoveryRetry.PendingNetworkDial.WAIT,
            DiscoveryRetry.pendingNetworkDial("starting", retry = true, wanted = true, attempt = 0, waitedMillis = deadline - 1),
        )
        assertEquals(
            DiscoveryRetry.PendingNetworkDial.EXPIRED,
            DiscoveryRetry.pendingNetworkDial("starting", retry = true, wanted = true, attempt = 0, waitedMillis = deadline),
        )
    }

    @Test fun stuckStartExpiresAndTheDeadlineTickCountsAShortReading() {
        val deadline = DiscoveryRetry.PENDING_NETWORK_DEADLINE_MS
        assertEquals(
            DiscoveryRetry.PendingNetworkDial.EXPIRED,
            DiscoveryRetry.pendingNetworkDial("starting", retry = false, wanted = false, attempt = 0, waitedMillis = deadline),
        )
        assertEquals("Couldn't start AppShare Network. Tap again.", DiscoveryRetry.PENDING_NETWORK_EXPIRED)
        assertEquals(
            DiscoveryRetry.PendingNetworkDial.EXPIRED,
            DiscoveryRetry.pendingNetworkDial(
                "starting", retry = false, wanted = false, attempt = 0,
                waitedMillis = deadline - 1, deadlineReached = true,
            ),
        )
        assertEquals(
            DiscoveryRetry.PendingNetworkDial.LAN_RETRY,
            DiscoveryRetry.pendingNetworkDial(
                "starting", retry = true, wanted = true, attempt = 2,
                waitedMillis = deadline - 1, deadlineReached = true,
            ),
        )
        assertEquals(
            DiscoveryRetry.PendingNetworkDial.WAIT,
            DiscoveryRetry.pendingNetworkDial(
                "needsLogin", retry = false, wanted = false, attempt = 0,
                waitedMillis = deadline - 1, deadlineReached = true,
            ),
        )
    }

    @Test fun userTapSupersedesAPendingEntryAndARetryKeepsIt() {
        assertTrue(DiscoveryRetry.explicitSessionSupersedesPending(retry = false))
        assertFalse(DiscoveryRetry.explicitSessionSupersedesPending(retry = true))
        assertTrue(DiscoveryRetry.pairedTapSupersedesPending())
    }

    @Test fun pendingNetworkOwnsOnlyTheMacThatIsWaiting() {
        assertTrue(DiscoveryRetry.pendingOwnsFailedDial("mac-a", "mac-a"))
        assertFalse(DiscoveryRetry.pendingOwnsFailedDial("mac-a", "mac-b"))
        assertFalse(DiscoveryRetry.pendingOwnsFailedDial(null, "mac-b"))
        assertFalse(DiscoveryRetry.pendingOwnsFailedDial("mac-a", null))
    }

    @Test fun terminalGoodbyesDoNotTakeTheQuietResumePath() {
        assertTrue(DiscoveryRetry.quietResume(revoked = false, goodbye = null))
        assertTrue(DiscoveryRetry.quietResume(revoked = false, goodbye = Goodbye("sleep", null, null, true)))
        assertTrue(DiscoveryRetry.quietResume(revoked = false, goodbye = Goodbye("windowSwitch", null, null, true)))
        for (reason in listOf(Goodbye.QUIT, Goodbye.REMOTE_OFF, Goodbye.INTERNET_OFF, Goodbye.UPDATE, Goodbye.BUSY, "ended")) {
            assertFalse(reason, DiscoveryRetry.quietResume(revoked = false, goodbye = Goodbye(reason, null, null, null)))
            assertFalse(reason, DiscoveryRetry.quietResume(revoked = false, goodbye = Goodbye(reason, null, null, false)))
        }
        assertFalse(DiscoveryRetry.quietResume(revoked = true, goodbye = Goodbye(Goodbye.REMOVED, null, null, true)))
        assertFalse(DiscoveryRetry.quietResume(revoked = true, goodbye = Goodbye(Goodbye.PAIRING_REQUIRED, null, null, true)))
        assertFalse(DiscoveryRetry.quietResume(revoked = true, goodbye = null))
        assertFalse(DiscoveryRetry.quietResume(revoked = true, goodbye = Goodbye("sleep", null, null, true)))
    }

    @Test fun heldAutoConnectDoesNotResumeLan() {
        assertNull(DiscoveryRetry.planLanResume(autoHold = true, userEnded = false, goodbyeReason = null, fresh = fresh, attempt = 1))
        val proceed = DiscoveryRetry.planLanResume(
            autoHold = false, userEnded = false, goodbyeReason = null, fresh = fresh, attempt = 0,
        )
        assertEquals(fresh, proceed?.target)
        assertEquals(1, proceed?.attempt)
        assertTrue(proceed!!.clearUserEnded)
        assertFalse(proceed.refreshDiscovery)
        assertNull(DiscoveryRetry.planLanResume(autoHold = false, userEnded = true, goodbyeReason = null, fresh = fresh, attempt = 1))
        assertNull(DiscoveryRetry.planLanResume(
            autoHold = false, userEnded = false, goodbyeReason = Goodbye.REMOVED, fresh = fresh, attempt = 1,
        ))
        assertNull(DiscoveryRetry.planLanResume(
            autoHold = false, userEnded = false, goodbyeReason = Goodbye.PAIRING_REQUIRED, fresh = null, attempt = 2,
        ))
        val missing = DiscoveryRetry.planLanResume(
            autoHold = false, userEnded = false, goodbyeReason = Goodbye.QUIT, fresh = null, attempt = 2,
        )
        assertEquals(2, missing?.attempt)
        assertTrue(missing!!.refreshDiscovery)
        assertTrue(missing.clearUserEnded)
    }

    @Test fun consecutiveFailuresBackOffWithACap() {
        var failures = 0
        val waits = List(8) {
            failures = DiscoveryRetry.nextFailure(failures, ranForMillis = 0)
            DiscoveryRetry.delay(failures)
        }
        assertEquals(listOf(1_000L, 2_000L, 4_000L, 8_000L, 16_000L, 30_000L, 30_000L, 30_000L), waits)
    }

    @Test fun failedResolveWaitsGrowAndCapAtEightSeconds() {
        val waits = (1..6).map { DiscoveryRetry.resolveDelay(it) }
        assertEquals(listOf(250L, 1_000L, 2_000L, 4_000L, 8_000L, 8_000L), waits)
    }

    @Test fun stableBrowserResetsTheWait() {
        assertEquals(6, DiscoveryRetry.nextFailure(6, ranForMillis = 29_999))
        val failures = DiscoveryRetry.nextFailure(6, ranForMillis = 30_000)
        assertEquals(1_000L, DiscoveryRetry.delay(failures))
    }
}
