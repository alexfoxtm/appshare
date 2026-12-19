package expo.modules.appsharemirror

import java.io.ByteArrayInputStream
import java.io.DataInputStream
import java.io.InputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketTimeoutException
import java.nio.ByteBuffer
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import android.content.Intent
import android.provider.MediaStore
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * The rules one send-files transfer protects. Each test is one rule; a red
 * test is a rule the branch broke.
 */
@org.junit.runner.RunWith(org.robolectric.RobolectricTestRunner::class)
@org.robolectric.annotation.Config(sdk = [34])
class HomeFileSendRulesTest {
  @get:Rule(order = 0)
  val limit: org.junit.rules.Timeout = org.junit.rules.Timeout.builder()
    .withTimeout(25, TimeUnit.SECONDS).withLookingForStuckThread(true).build()

  @get:Rule(order = 1)
  val temp = TemporaryFolder()

  // The Mac's JSONEncoder writes a UUID in uppercase.
  private val grant = "78976419-CA86-41B9-A6D3-FE5A7BAE0364"
  private val macId = "ABCDEFGH23456789"

  private suspend fun ready(h: Harness): MacPeer {
    val peer = h.open(); h.session.start(); peer.read(); peer.send(status())
    h.events.await { it.link == HomeFileLink.READY }
    return peer
  }

  private fun <T> within(millis: Long, body: () -> T): T? {
    val f = java.util.concurrent.CompletableFuture<T?>()
    Thread { f.complete(runCatching(body).getOrNull()) }.apply { isDaemon = true }.start()
    return runCatching { f.get(millis, TimeUnit.MILLISECONDS) }.getOrNull()
  }

  @Test fun theMacGrantIsAcceptedInAnyCase() = runBlocking {
    Harness().use { h ->
      val peer = h.open(); h.session.start(); peer.read()
      peer.send(status(grant = "0F5C2F5E-6A1B-4C3D-9E8F-0A1B2C3D4E5F"))
      val e = h.events.await { it.link == HomeFileLink.READY || it.link == HomeFileLink.NOT_ALLOWED }
      assertEquals(HomeFileLink.READY, e.link)
    }
  }

  @Test fun aPipeSentAgainAfterStopStillHasItsBytes() = runBlocking {
    Harness().use { h ->
      val peer = ready(h)
      val id = h.addSource(PipeSource(ByteArray(200_000) { 5 }))
      h.session.send(listOf(id))
      val offer = peer.readUpload(); assertEquals(200_000, offer.size)
      peer.send(accept(offer.id, 65_536)); peer.readChunk()
      h.session.stop()
      assertEquals(18, peer.readUpload().op)
      assertEquals(HomeFileState.READY, h.session.event().items.single().state)
      h.session.send(listOf(id))
      assertEquals("second offer size", 200_000, peer.readUpload().size)
    }
  }

  @Test fun aPipeSendAgainAfterAnUnconfirmedItemStillHasItsBytes() = runBlocking {
    Harness().use { h ->
      val peer = ready(h)
      val id = h.addSource(PipeSource(ByteArray(1000) { 5 }))
      h.session.send(listOf(id))
      val offer = peer.readUpload()
      peer.send(accept(offer.id, 65_536)); peer.readChunk()
      h.events.await { !it.sending && it.items.single().reason == HomeFileReason.NO_ANSWER }
      h.session.send(listOf(id))
      var again = peer.readUpload()
      while (again.op != 13) again = peer.readUpload()
      peer.send(accept(again.id, 65_536)); peer.send(receipt(again.id))
      val e = h.events.await {
        it.items.single().state == HomeFileState.SENT || it.items.single().state == HomeFileState.FAILED
      }
      assertEquals("size offered, state=${e.items.single().state}", 1000, again.size)
    }
  }

  @Test fun aTruncatedPipeIsNeverOfferedAsWhole() {
    val picks = HomeFilePicks(temp.newFolder())
    val e = picks.add(PipeSource(ByteArray(1000), declaredSize = 150_000))!!
    val r = picks.prepare(e.id) { false }
    picks.close()
    assertTrue("$r", r is HomeFilePickResult.Failed)
  }

  private fun androidSource(file: java.io.File, size: Long): HomeFileSource {
    val pfd = android.os.ParcelFileDescriptor.open(file, android.os.ParcelFileDescriptor.MODE_READ_ONLY)
    val c = AndroidHomeFileSource::class.java.declaredConstructors.first { it.parameterCount == 7 }
    c.isAccessible = true
    return c.newInstance("doc.bin", size, null, true, pfd, 0L, null) as HomeFileSource
  }

  @Test fun aFileThatGrewAfterThePickIsNeverSentTruncated() {
    val file = temp.newFile("doc.bin").apply { writeBytes(ByteArray(1000) { 1 }) }
    val picks = HomeFilePicks(temp.newFolder())
    val e = picks.add(androidSource(file, 1000))!!
    file.appendBytes(ByteArray(5000) { 2 })
    val r = picks.prepare(e.id) { false }
    picks.close()
    assertTrue("$r", r is HomeFilePickResult.Failed)
  }

  @Test fun aRewriteAfterHashingIsSeenBeforeTheLastPiece() {
    val file = temp.newFile("doc.bin").apply { writeBytes(ByteArray(1000) { 1 }) }
    val picks = HomeFilePicks(temp.newFolder())
    val e = picks.add(androidSource(file, 1000))!!
    assertTrue("${picks.prepare(e.id) { false }}", picks.prepare(e.id) { false } is HomeFilePickResult.Ready)
    file.writeBytes(ByteArray(9000) { 2 }); file.setLastModified(5_000)
    val same = picks.unchanged(e.id)
    picks.close()
    assertFalse("unchanged() after a rewrite", same)
  }

  @Test fun aLinkLostWhileSendingReleasesAndCanReconnect() = runBlocking {
    Harness().use { h ->
      val peer = ready(h)
      val id = h.add(ByteArray(200_000) { 7 })
      h.session.send(listOf(id))
      val offer = peer.readUpload(); peer.send(accept(offer.id, 65_536)); peer.readChunk()
      peer.other.close()
      h.events.await { it.stop == HomeFileStop.LOST }
      Thread.sleep(700)
      assertEquals(HomeFileLink.CLOSED, h.session.event().link)
      assertEquals("route released", null, HomeTerminalAdmission.filesBlocker())

      val next = h.open(); h.session.start(); h.session.foreground()
      next.other.soTimeout = 3_000
      assertEquals(23, runCatching { next.read().first }.getOrNull())
    }
  }

  @Test fun leavingWhileSendingClosesTheLinkAndReleases() = runBlocking {
    Harness().use { h ->
      val peer = ready(h)
      val id = h.add(ByteArray(200_000) { 7 })
      h.session.send(listOf(id))
      val offer = peer.readUpload(); peer.send(accept(offer.id, 65_536)); peer.readChunk()
      h.session.background()
      Thread.sleep(700)
      assertEquals("CLOSED/true", "${h.session.event().link}/${peer.client.isClosed}")
      assertEquals("the route is free", null, HomeTerminalAdmission.filesBlocker())
      assertTrue("another Mac can take it", HomeTerminalAdmission.reserveFiles("another-mac"))
      HomeTerminalAdmission.releaseFiles("another-mac")
      assertTrue("a Mirror can take it too", HomeTerminalAdmission.noteMirror("m"))
      HomeTerminalAdmission.forgetMirror("m")
    }
  }

  @Test fun tryAgainAfterAFailedDialDials() = runBlocking {
    Harness().use { h ->
      h.route.fail = true; h.session.start()
      h.events.await { it.link == HomeFileLink.UNREACHABLE }
      Thread.sleep(200)
      h.route.fail = false
      val peer = h.open(); h.session.start(); h.session.reconnectForStatus()
      peer.other.soTimeout = 1500
      assertEquals(23, runCatching { peer.read().first }.getOrNull())
    }
  }

  @Test fun stopWhilePreparingLeavesTheItemSendable() = runBlocking {
    Harness().use { h ->
      ready(h)
      val s = BlockingSource("slow.bin", ByteArray(1000)); val id = h.addSource(s)
      h.session.send(listOf(id)); s.entered.await()
      h.session.stop()
      val during = h.session.event().items.single().state
      s.release.countDown(); Thread.sleep(500)
      val after = h.session.event().items.single()
      assertEquals("READY/READY/null", "$during/${after.state}/${after.reason}")
    }
  }

  @Test fun aRefusedItemCanBeSentAgain() = runBlocking {
    Harness().use { h ->
      val peer = ready(h)
      val id = h.add(ByteArray(1000))
      h.session.send(listOf(id)); val offer = peer.readUpload()
      peer.send(
        packet(209, byteArrayOf(18) + JSONObject().put("id", offer.id).put("reason", "busy").toString().toByteArray()),
      )
      h.events.await { it.stop == HomeFileStop.BUSY }
      h.session.send(listOf(id))
      val op = within(3_000) { var o: Int; do { o = peer.readUpload().op } while (o != 13); o }
      assertEquals(13, op)
      assertTrue("${h.session.event().items.single()}", h.session.event().items.single().state != HomeFileState.FAILED)
    }
  }

  @Test fun aLostGrantShowsNotAllowedAndNoOfferGoesWithoutOne() = runBlocking {
    Harness().use { h ->
      val peer = ready(h)
      val id = h.add(ByteArray(200_000))
      h.session.send(listOf(id)); val offer = peer.readUpload()
      peer.send(accept(offer.id, 65_536)); peer.readChunk()
      peer.send(status(grant = null, receive = false))
      h.events.await { it.stop == HomeFileStop.NOT_ALLOWED }
      val link = h.session.event().link
      peer.readUpload()
      h.session.send(listOf(id)); peer.other.soTimeout = 1000
      val second = runCatching { peer.readUpload() }.getOrNull()
      assertEquals("NOT_ALLOWED/null", "$link/${second?.let { "offer grant='${it.grant}'" }}")
    }
  }

  @Test fun anUnlockWithoutPermissionLeavesLocked() = runBlocking {
    Harness().use { h ->
      val peer = h.open(); h.session.start(); peer.read()
      peer.send(status(locked = true, receive = false, grant = null))
      h.events.await { it.link == HomeFileLink.LOCKED }
      peer.send(status(receive = false, grant = null)); Thread.sleep(900)
      assertEquals(HomeFileLink.NOT_ALLOWED, h.session.event().link)
    }
  }

  @Test fun aChangedFileTellsTheMacBeforeTheNextOffer() = runBlocking {
    Harness().use { h ->
      val peer = ready(h)
      val s = MemorySource("a.bin", ByteArray(100_000)); val a = h.addSource(s); val b = h.add(ByteArray(10))
      h.session.send(listOf(a, b)); val offer = peer.readUpload()
      s.identity = s.identity?.copy(size = 5)
      peer.send(accept(offer.id, 65_536))
      // The next frame is a chunk or the cancel; the cancel must come before any next offer.
      var op = peer.readUpload().op
      while (op == 15) op = peer.readUpload().op
      assertEquals("a changed file is cancelled before the next offer", 18, op)
    }
  }

  @Test fun aStoppedBatchNeverBreaksTheNextOne() = runBlocking {
    Harness().use { h ->
      val peer = ready(h)
      val s = BlockingSource("slow.bin", ByteArray(1000)); val a = h.addSource(s); val b = h.add(ByteArray(2000))
      h.session.send(listOf(a)); s.entered.await(); h.session.stop()
      h.session.send(listOf(b)); val offer = peer.readUpload()
      s.release.countDown(); Thread.sleep(300)
      peer.send(accept(offer.id, 65_536))
      val chunk = within(3_000) { peer.readChunk().size }
      assertEquals(2000, chunk)
      assertEquals(HomeFileState.READY, h.session.event().items.first().state)
    }
  }

  @Test fun theSameIdTwiceIsSentOnce() = runBlocking {
    Harness().use { h ->
      val peer = ready(h)
      val id = h.add(ByteArray(10))
      h.session.send(listOf(id, id)); val offer = peer.readUpload()
      peer.send(accept(offer.id, 65_536)); peer.readChunk(); peer.send(receipt(offer.id))
      peer.other.soTimeout = 1000
      assertEquals(null, runCatching { peer.readUpload().op }.getOrNull())
    }
  }

  @Test fun anOldDialDoesNotReleaseTheNewReservation() = runBlocking {
    Harness().use { h ->
      val gate = java.util.concurrent.CountDownLatch(1)
      h.route.gate = gate
      h.session.start(); Thread.sleep(300)
      h.session.background(); h.session.foreground()
      val peer = h.open(); peer.read(); peer.send(status())
      h.events.await { it.link == HomeFileLink.READY }
      gate.countDown(); h.open(); Thread.sleep(800)
      assertEquals("READY/false", "${h.session.event().link}/${HomeTerminalAdmission.noteMirror("m")}")
    }
  }

  @Test fun theSameOwnerOnAnotherMacIsANewSession() {
    val m = Any(); HomeFileRegistry.bindModule(m, true)
    val hello = MirrorNegotiatedHello("1", "1", 1, "p", filesOnly = true)
    val a = HomeFileRegistry.open(
      m, 9, macId, "r1", ScriptedRoute(), hello, HomeFilePicks(temp.newFolder()), publish = {},
    )
    val b = HomeFileRegistry.open(
      m, 9, "ZZZZZZZZ23456789", "r2", ScriptedRoute(), hello, HomeFilePicks(temp.newFolder()), publish = {},
    )
    HomeFileRegistry.destroy(m)
    assertTrue("same session returned for another Mac", a !== b)
  }

  @Test fun aLongEmojiNameIsAccepted() {
    val c = HomeFileWire.clean("\uD83D\uDE00".repeat(100) + ".jpg")
    assertTrue("${c.toByteArray().size} bytes", HomeFileWire.validName(c))
  }

  @Test fun aMimeTypeIsLowercaseOrOmitted() {
    val m = HomeFileWire.cleanMimeType("Image/JPEG")
    assertTrue("$m", m == null || m == m.lowercase())
  }

  @Test fun theScreenIsHeldOnlyWhileAFileIsSending() = runBlocking {
    Harness().use { h ->
      val peer = ready(h)
      assertEquals("idle holds nothing", emptyList<Boolean>(), h.awake.toList())
      val id = h.add(ByteArray(1000))
      h.session.send(listOf(id))
      val offer = peer.readUpload()
      assertEquals("the offer holds it", listOf(true), h.awake.toList())
      peer.send(accept(offer.id, 65_536)); peer.readChunk(); peer.send(receipt(offer.id))
      h.events.await { !it.sending && it.items.single().state == HomeFileState.SENT }
      assertEquals("the receipt gives it back", listOf(true, false), h.awake.toList())
    }
  }

  @Test fun aStopAndLeavingGiveTheScreenBack() = runBlocking {
    Harness().use { h ->
      val peer = ready(h)
      val a = h.add(ByteArray(200_000) { 7 })
      h.session.send(listOf(a)); peer.readUpload()
      h.session.stop()
      h.events.await { it.stop == HomeFileStop.CANCELLED && !it.sending }
      assertEquals("Stop gives it back", listOf(true, false), h.awake.toList())

      val b = h.add(ByteArray(200_000) { 7 })
      // The Stop already told the Mac to drop the abandoned transfer.
      assertEquals(HomeFileWire.Op.CANCEL.value, peer.readUpload().op)
      h.session.send(listOf(b))
      assertEquals(HomeFileWire.Op.OFFER.value, peer.readUpload().op)
      h.session.background()
      h.events.await { it.stop == HomeFileStop.BACKGROUND }
      assertEquals("leaving gives it back", listOf(true, false, true, false), h.awake.toList())
    }
  }

  @Test fun sendRemainingWithNoLiveLinkDialsOnceAndSendsOnTheGrant() = runBlocking {
    Harness().use { h ->
      val first = ready(h)
      val id = h.add(ByteArray(64) { 1 })
      first.other.close()
      h.events.await { it.link == HomeFileLink.CLOSED }
      val next = h.open()
      val before = h.route.dials.get()
      h.session.send(listOf(id))
      next.read()
      next.send(status())
      val offer = next.readUpload()
      assertEquals(HomeFileWire.Op.OFFER.value, offer.op)
      assertEquals("one dial for one tap", before + 1, h.route.dials.get())
      next.expectNoUpload(300)
      assertEquals("no dial loop", before + 1, h.route.dials.get())
    }
  }

  @Test fun aFailedSendRemainingDialWaitsForTheNextTap() = runBlocking {
    Harness().use { h ->
      h.route.fail = true
      val id = h.add(ByteArray(64) { 1 })
      h.session.send(listOf(id))
      h.events.await { it.link == HomeFileLink.UNREACHABLE }
      Thread.sleep(400)
      assertEquals("no retry without a tap", 1, h.route.dials.get())
      h.session.send(listOf(id))
      Thread.sleep(300)
      assertEquals("the next tap dials once more", 2, h.route.dials.get())
    }
  }

  @Test fun aStopDuringTheLastPieceKeepsItUnconfirmed() = runBlocking {
    Harness().use { h ->
      val peer = ready(h)
      val id = h.add(ByteArray(65_536) { 7 })
      h.session.send(listOf(id))
      val offer = peer.readUpload()
      peer.send(accept(offer.id, 65_536))
      // One piece is the whole file; the Mac never reads it, so the last
      // piece's write is still blocked when Stop lands.
      h.events.await { it.items.single().state == HomeFileState.UNCONFIRMED }
      h.session.stop()
      h.events.await { it.stop == HomeFileStop.CANCELLED && !it.sending }
      assertEquals(HomeFileState.UNCONFIRMED, h.session.event().items.single().state)
    }
  }

  @Test fun aFastReceiptIsKept() = runBlocking {
    Harness().use { h ->
      val peer = ready(h)
      val id = h.add(ByteArray(1000))
      h.session.send(listOf(id))
      val offer = peer.readUpload()
      peer.send(accept(offer.id, 65_536))
      // The receipt arrives while the last piece is still being written.
      peer.send(receipt(offer.id))
      peer.readChunk()
      val e = h.events.await { !it.sending && it.items.single().state == HomeFileState.SENT }
      assertEquals(HomeFileState.SENT, e.items.single().state)
    }
  }

  @Test fun aStopLeavesTheQueuedFilesUnsent() = runBlocking {
    Harness().use { h ->
      val peer = ready(h)
      val slow = BlockingSource("slow.bin", ByteArray(1000))
      val a = h.addSource(slow)
      val b = h.add(ByteArray(2000))
      h.session.send(listOf(a, b))
      slow.entered.await()
      h.session.stop()
      slow.release.countDown()
      peer.expectNoUpload(400)
      assertEquals(HomeFileState.READY, h.session.event().items.last().state)
    }
  }

  @Test fun aLostLinkWhilePreparingLeavesTheItemSendable() = runBlocking {
    Harness().use { h ->
      val peer = ready(h)
      val slow = BlockingSource("slow.bin", ByteArray(1000))
      val id = h.addSource(slow)
      h.session.send(listOf(id))
      slow.entered.await()
      peer.other.close()
      h.events.await { it.stop == HomeFileStop.LOST }
      slow.release.countDown()
      Thread.sleep(300)
      val item = h.session.event().items.single()
      assertEquals("READY/null", "${item.state}/${item.reason}")
    }
  }

  @Test fun removeWorksAfterAFailedConnect() = runBlocking {
    Harness().use { h ->
      h.route.fail = true
      h.session.start()
      h.events.await { it.link == HomeFileLink.UNREACHABLE }
      val id = h.add(ByteArray(4))
      h.session.remove(id)
      assertTrue("the list is empty", h.session.event().items.isEmpty())
    }
  }

  @Test fun anUnlockWithoutPermissionAfterAReadyLinkIsNotAllowed() = runBlocking {
    Harness().use { h ->
      val peer = ready(h)
      peer.send(status(locked = true, receive = false))
      h.events.await { it.link == HomeFileLink.LOCKED }
      peer.send(status(receive = false, grant = null))
      h.events.await { it.link == HomeFileLink.NOT_ALLOWED }
      Unit
    }
  }

  @Test fun aSilentMacIsCancelledBeforeTheItemGivesUp() = runBlocking {
    Harness().use { h ->
      val peer = ready(h)
      val id = h.add(ByteArray(200_000) { 7 })
      h.session.send(listOf(id))
      val offer = peer.readUpload()
      peer.send(accept(offer.id, 65_536)); peer.readChunk()
      // No ack: the window is spent and the 800 ms timeout runs out.
      assertEquals("the Mac is told to drop it", HomeFileWire.Op.CANCEL.value, peer.readUpload().op)
      h.events.await { it.items.single().reason == HomeFileReason.NO_ANSWER }
      Unit
    }
  }

  @Test fun aRefusedReservationDoesNotBlockTheNextTry() = runBlocking {
    Harness().use { h ->
      assertTrue(HomeTerminalAdmission.noteMirror("m"))
      h.session.start()
      h.events.await { it.link == HomeFileLink.BLOCKED_BY_MIRROR }
      HomeTerminalAdmission.forgetMirror("m")
      val peer = h.open()
      h.session.start()
      peer.read()
      assertEquals("the second start dialed", 1, h.route.dials.get())
    }
  }

  @Test fun aStopWhenTheRowTurnsSendingLeavesItReady() = runBlocking {
    Harness().use { h ->
      ready(h)
      val id = h.add(ByteArray(1000))
      // The event callback runs where the row turns sending, before its
      // transfer exists: Stop exactly in that window.
      h.publishHook.set { event ->
        if (event.items.any { it.state == HomeFileState.SENDING }) h.session.stop()
      }
      h.session.send(listOf(id))
      h.events.await { it.stop == HomeFileStop.CANCELLED && !it.sending }
      assertEquals(HomeFileState.READY, h.session.event().items.single().state)
    }
  }

  @Test fun anEarlyReceiptIsNotKeptBeforeTheLastByteLeft() = runBlocking {
    Harness().use { h ->
      val peer = ready(h)
      val id = h.add(ByteArray(200_000) { 7 })
      h.session.send(listOf(id))
      val offer = peer.readUpload()
      peer.send(accept(offer.id, 65_536)); peer.readChunk()
      // A receipt while 134 464 bytes have not left is not proof of anything.
      peer.send(receipt(offer.id))
      Thread.sleep(300)
      assertEquals(HomeFileState.SENDING, h.session.event().items.single().state)
      // The transfer still goes on and ends on its real receipt.
      peer.send(ack(offer.id, 65_536))
      var sent = 65_536L
      while (sent < 200_000) {
        sent += peer.readChunk().size
        peer.send(ack(offer.id, sent))
      }
      peer.send(receipt(offer.id))
      h.events.await { !it.sending && it.items.single().state == HomeFileState.SENT }
      Unit
    }
  }

  @Test fun aSlowNextFileIsPreparedWhileTheCurrentOneSends() = runBlocking {
    // A long ack timeout keeps the first file open while the second hashes.
    Harness(ackTimeoutMillis = 6_000).use { h ->
      val peer = ready(h)
      val first = h.add(ByteArray(200_000) { 1 })
      val slow = SlowSource("slow.bin", ByteArray(100_000) { 2 }, readMillis = 2_500)
      val second = h.addSource(slow)
      h.session.send(listOf(first, second))
      val offer = peer.readUpload()
      peer.send(accept(offer.id, 65_536))
      peer.readChunk()
      assertTrue("the next file was read during the first send", slow.done.await(4, TimeUnit.SECONDS))
      var acked = 65_536L
      while (acked < 200_000) {
        // The window is one chunk: ack the last one before the next can go.
        peer.send(ack(offer.id, acked))
        acked += peer.readChunk().size
      }
      val endedAt = System.nanoTime()
      peer.send(receipt(offer.id))
      val secondOffer = peer.readUpload()
      val gapMillis = (System.nanoTime() - endedAt) / 1_000_000
      assertEquals(HomeFileWire.Op.OFFER.value, secondOffer.op)
      assertTrue("gap $gapMillis ms after the first file ended", gapMillis < 2_000)
    }
  }


  @Test fun thePhotoPickerOffersImagesAndVideosWithoutANewPermission() {
    val modern = HomeFilePicker.photos(34)
    assertEquals(android.provider.MediaStore.ACTION_PICK_IMAGES, modern.action)
    // The photo picker shows only photos and videos: */* offers both.
    assertEquals("*/*", modern.type)
    assertEquals(
      HomeFileWire.MAX_FILES,
      modern.getIntExtra(android.provider.MediaStore.EXTRA_PICK_IMAGES_MAX, 0),
    )

    val old = HomeFilePicker.photos(30)
    assertEquals(android.content.Intent.ACTION_OPEN_DOCUMENT, old.action)
    assertEquals("*/*", old.type)
    assertEquals(
      listOf("image/*", "video/*"),
      old.getStringArrayExtra(android.content.Intent.EXTRA_MIME_TYPES)?.toList(),
    )
  }

  @Test fun theHomeFilesEventIsDeclaredToExpo() {
    // Expo throws for an event name the module did not declare: the screen
    // would never hear one event.
    assertTrue("homeFiles is declared", AppShareMirrorModule.HOME_EVENTS.contains("homeFiles"))
  }

  @Test fun onlyARealStopEndsTheFilesSend() {
    assertFalse(
      "the shade or split screen only pauses",
      endsFilesSendOnStop(androidx.lifecycle.Lifecycle.Event.ON_PAUSE, false),
    )
    assertTrue(
      "home, an app switch or the lock stops it",
      endsFilesSendOnStop(androidx.lifecycle.Lifecycle.Event.ON_STOP, false),
    )
    assertFalse(
      "a rotation is not a background",
      endsFilesSendOnStop(androidx.lifecycle.Lifecycle.Event.ON_STOP, true),
    )
  }

  @Test fun aCancelledCopyIsNotLeftReady() = runBlocking {
    Harness().use { h ->
      ready(h)
      val slow = BlockingStreamSource()
      val id = h.addSource(slow)
      h.session.send(listOf(id))
      slow.entered.await()
      h.session.stop()
      slow.release.countDown()
      h.events.await { it.stop == HomeFileStop.CANCELLED && !it.sending }
      Thread.sleep(300)
      val item = h.session.event().items.single()
      assertEquals("FAILED/UNREADABLE", "${item.state}/${item.reason}")
    }
  }

  @Test fun aMacThatNeverAcceptsIsCancelled() = runBlocking {
    Harness().use { h ->
      val peer = ready(h)
      val id = h.add(ByteArray(10))
      h.session.send(listOf(id))
      peer.readUpload()
      // No accept: the offer may still be live on the Mac.
      assertEquals(HomeFileWire.Op.CANCEL.value, peer.readUpload().op)
      h.events.await { it.items.single().reason == HomeFileReason.NO_ANSWER }
      Unit
    }
  }

  @Test fun theScreenIsHeldWhileTheFirstFilePrepares() = runBlocking {
    Harness().use { h ->
      ready(h)
      val slow = BlockingSource("slow.bin", ByteArray(1000))
      val id = h.addSource(slow)
      h.session.send(listOf(id))
      slow.entered.await()
      assertEquals("held during the copy", listOf(true), h.awake.toList())
      h.session.stop()
      slow.release.countDown()
      Unit
    }
  }

  @Test fun aQueuedSendDoesNotFireAfterARefusedReservation() = runBlocking {
    Harness().use { h ->
      assertTrue(HomeTerminalAdmission.noteMirror("m"))
      val id = h.add(ByteArray(64))
      h.session.send(listOf(id))
      h.events.await { it.link == HomeFileLink.BLOCKED_BY_MIRROR }
      HomeTerminalAdmission.forgetMirror("m")
      val peer = h.open()
      h.session.start()
      peer.read(); peer.send(status())
      h.events.await { it.link == HomeFileLink.READY }
      peer.expectNoUpload(400)
      Unit
    }
  }

  @Test fun aQueuedSendDoesNotSurviveStop() = runBlocking {
    Harness().use { h ->
      val gate = java.util.concurrent.CountDownLatch(1)
      h.route.gate = gate
      val id = h.add(ByteArray(64))
      h.session.send(listOf(id))
      h.session.stop()
      gate.countDown()
      val peer = h.open()
      peer.read(); peer.send(status())
      h.events.await { it.link == HomeFileLink.READY }
      peer.expectNoUpload(400)
      Unit
    }
  }

  @Test fun aFailedOpenHearsUnreachableNotSilence() = runBlocking {
    Harness().use { h ->
      // The module answers a failed open with this: the screen sees a link
      // state instead of a promise nobody reads.
      h.session.unreachable()
      h.events.await { it.link == HomeFileLink.UNREACHABLE }
      Unit
    }
  }

  @Test
  fun aCopiedPipeKeepsItsDescriptorOpenForTheCompletenessCheck() {
    val pipe = android.os.ParcelFileDescriptor.createPipe()
    val bytes = ByteArray(4096) { (it % 251).toByte() }
    val writer = Thread {
      runCatching {
        java.io.FileOutputStream(pipe[1].fileDescriptor).use { it.write(bytes) }
      }
      runCatching { pipe[1].close() }
    }.apply { start() }
    val picks = HomeFilePicks(temp.newFolder())
    val entry = picks.add(pipeSource(pipe[0])) ?: error("not added")
    val result = picks.prepare(entry.id) { false }
    val stillOpen = pipe[0].fileDescriptor.valid()
    picks.close()
    writer.join(5_000)
    assertTrue("the pick's descriptor is still open", stillOpen)
    assertTrue("$result", result is HomeFilePickResult.Ready)
    assertEquals(bytes.size.toLong(), (result as HomeFilePickResult.Ready).size)
  }

  private fun pipeSource(read: android.os.ParcelFileDescriptor): HomeFileSource {
    val c = AndroidHomeFileSource::class.java.declaredConstructors.first { it.parameterCount == 7 }
    c.isAccessible = true
    return c.newInstance("pipe.bin", null, null, false, read, 0L, null) as HomeFileSource
  }

  /** A cloud pick whose stream never delivers: the copy sits in a read. */
  private class BlockingStreamSource : HomeFileSource {
    val entered = java.util.concurrent.CountDownLatch(1)
    val release = java.util.concurrent.CountDownLatch(1)
    override val name = "cloud.bin"
    override val declaredSize: Long? = null
    override val mimeType: String? = null
    override val seekable = false
    override fun identity(): HomeFileIdentity? = null
    override fun readAt(offset: Long, buffer: ByteArray, length: Int): Int =
      throw UnsupportedOperationException()

    override fun openStream(): InputStream = object : InputStream() {
      override fun read(): Int {
        entered.countDown()
        release.await()
        return -1
      }
    }

    override fun close() = Unit
  }

  @Test fun aCancelledPrefetchIsNotLeftReady() = runBlocking {
    Harness().use { h ->
      val peer = ready(h)
      val first = h.add(ByteArray(200_000) { 1 })
      val slow = BlockingStreamSource()
      val second = h.addSource(slow)
      h.session.send(listOf(first, second))
      peer.readUpload()
      // The first file is on the wire; the second file's copy runs meanwhile.
      slow.entered.await()
      h.session.stop()
      slow.release.countDown()
      h.events.await { it.stop == HomeFileStop.CANCELLED && !it.sending }
      Thread.sleep(300)
      val row = h.session.event().items.first { it.id == second }
      assertEquals("FAILED/UNREADABLE", "${row.state}/${row.reason}")
    }
  }

  private inner class Harness(private val ackTimeoutMillis: Long = 800) : AutoCloseable {
    init {
      HomeTerminalAdmission.invalidate()
    }

    val route = ScriptedRoute()
    val events = Channel<HomeFilesEvent>(Channel.UNLIMITED)
    /** Runs inside the session's publish, under its lock: a deterministic race hook. */
    val publishHook = java.util.concurrent.atomic.AtomicReference<((HomeFilesEvent) -> Unit)?>(null)
    val awake = java.util.concurrent.CopyOnWriteArrayList<Boolean>()
    val picks = HomeFilePicks(temp.newFolder(), maxFileSize = HomeFileWire.MAX_FILE_SIZE)
    val session = HomeFileSession(
      1, macId, "rev-1", route,
      MirrorNegotiatedHello("0.7.0", "1", 1, "Test phone", filesOnly = true),
      picks,
      { event ->
        publishHook.get()?.invoke(event)
        events.trySend(event)
      },
      keepAwake = { awake.add(it) },
      timings = HomeFileSession.Timings(
        notAllowedMillis = 250,
        outdatedMillis = 400,
        offerSpacingMillis = 1,
        ackTimeoutMillis = ackTimeoutMillis,
        rateLimitDelayMillis = 10,
        progressIntervalMillis = 0,
        dialTimeoutMillis = 3_000,
      ),
    )

    fun open(): MacPeer = MacPeer().also { route.pending.put(it) }

    fun add(bytes: ByteArray): String = addSource(MemorySource("file-${bytes.size}.bin", bytes))

    fun addSource(source: HomeFileSource): String {
      val id = session.add(source) ?: error("not added")
      // The add publishes one snapshot, as reading it always has.
      assertEquals(id, session.event().items.last().id)
      return id
    }

    override fun close() {
      session.close()
      HomeTerminalAdmission.invalidate()
    }
  }

  private class ScriptedRoute : MirrorHomeRouteSource {
    val pending = LinkedBlockingQueue<MacPeer>()
    val dials = java.util.concurrent.atomic.AtomicInteger()
    @Volatile var fail = false
    @Volatile var gate: java.util.concurrent.CountDownLatch? = null

    override fun captureTicket(
      macId: String, revision: String?, deadlineNanos: Long, isCurrent: () -> Boolean,
    ): MirrorHomeRouteSource.Ticket = object : MirrorHomeRouteSource.Ticket {
      override fun open(): MirrorHomeRouteSource.Link {
        dials.incrementAndGet()
        val g = gate; gate = null; g?.await()
        if (fail) throw MirrorHomeRouteSource.OpenError(MirrorHomeRouteSource.Reason.UNAVAILABLE)
        val peer = pending.poll(5, TimeUnit.SECONDS)
          ?: throw MirrorHomeRouteSource.OpenError(MirrorHomeRouteSource.Reason.UNAVAILABLE)
        return object : MirrorHomeRouteSource.Link {
          override fun socketIfCurrent(): Socket? = peer.client.takeIf { !it.isClosed }
          override fun close() {
            peer.close()
          }
        }
      }

      override fun cancel() = Unit
      override fun observeRevocation(retire: () -> Unit): () -> Unit = { }
    }
  }

  private open class MemorySource(
    override val name: String,
    private val bytes: ByteArray,
    override val mimeType: String? = null,
  ) : HomeFileSource {
    override val declaredSize: Long = bytes.size.toLong()
    override val seekable = true
    var identity: HomeFileIdentity? = HomeFileIdentity(bytes.size.toLong(), 1, "memory")
    var failOnRead = false

    override fun identity(): HomeFileIdentity? = identity

    override fun readAt(offset: Long, buffer: ByteArray, length: Int): Int {
      if (failOnRead) throw SecurityException("revoked")
      if (offset >= bytes.size) return -1
      val count = minOf(length.toLong(), bytes.size - offset).toInt()
      bytes.copyInto(buffer, 0, offset.toInt(), offset.toInt() + count)
      return count
    }

    override fun openStream(): InputStream = ByteArrayInputStream(bytes)
    override fun close() = Unit
  }

  private class PipeSource(val bytes: ByteArray, override val declaredSize: Long? = null) : HomeFileSource {
    override val name = "cloud.bin"
    override val mimeType: String? = null
    override val seekable = false
    private val one = ByteArrayInputStream(bytes) // one fd: a second openStream continues where it stopped
    override fun identity(): HomeFileIdentity? = null
    override fun readAt(offset: Long, buffer: ByteArray, length: Int): Int =
      throw UnsupportedOperationException()
    override fun openStream(): InputStream = one
    override fun close() = Unit
  }

  private class BlockingSource(name: String, bytes: ByteArray) : MemorySource(name, bytes) {
    val entered = java.util.concurrent.CountDownLatch(1)
    val release = java.util.concurrent.CountDownLatch(1)
    override fun readAt(offset: Long, buffer: ByteArray, length: Int): Int {
      entered.countDown(); release.await(); return super.readAt(offset, buffer, length)
    }
  }

  /** Sleeps once on its first read: a file that takes a while to get ready. */
  private class SlowSource(
    name: String, bytes: ByteArray, private val readMillis: Long,
  ) : MemorySource(name, bytes) {
    val entered = java.util.concurrent.CountDownLatch(1)
    val done = java.util.concurrent.CountDownLatch(1)
    private val first = java.util.concurrent.atomic.AtomicBoolean(true)
    override fun readAt(offset: Long, buffer: ByteArray, length: Int): Int {
      if (first.getAndSet(false)) {
        entered.countDown()
        Thread.sleep(readMillis)
        done.countDown()
      }
      return super.readAt(offset, buffer, length)
    }
  }

  private data class Upload(
    val op: Int, val id: String, val size: Int = 0, val window: Long = 0,
    val grant: String? = null, val name: String? = null,
  )

  private inner class MacPeer : AutoCloseable {
    val client = Socket()
    val other: Socket
    private val input: DataInputStream

    init {
      ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { server ->
        client.sendBufferSize = 4096
        client.tcpNoDelay = true
        client.connect(InetSocketAddress(InetAddress.getByName("127.0.0.1"), server.localPort))
        other = server.accept()
      }
      other.soTimeout = 4_000
      // Small buffers so a big write really blocks when the Mac does not read.
      other.receiveBufferSize = 1024
      input = DataInputStream(other.getInputStream())
    }

    fun send(bytes: ByteArray) = other.getOutputStream().write(bytes)

    fun read(): Pair<Int, ByteArray> {
      val header = ByteArray(14)
      input.readFully(header)
      val length = ByteBuffer.wrap(header).getInt(10)
      val payload = ByteArray(length)
      input.readFully(payload)
      return (header[0].toInt() and 255) to payload
    }

    fun readApp(): Pair<Int, ByteArray> {
      while (true) {
        val packet = read()
        if (packet.first == MirrorWireKind.PING.value) {
          send(header(MirrorWireKind.PONG.value, packet.second.size) + packet.second)
          continue
        }
        return packet
      }
    }

    fun readUpload(): Upload {
      val (kind, payload) = readApp()
      assertEquals(209, kind)
      val op = payload[0].toInt()
      return when (HomeFileWire.Op.entries.first { it.value == op }) {
        HomeFileWire.Op.CHUNK -> {
          val id = payload.decodeToString(1, 37)
          Upload(op, id, payload.size - HomeFileWire.CHUNK_HEADER_BYTES)
        }
        HomeFileWire.Op.OFFER -> {
          val json = JSONObject(payload.decodeToString(1, payload.size))
          Upload(
            op, json.getString("id"), json.getLong("size").toInt(), 0,
            json.optString("uploadGrant"), json.getString("name"),
          )
        }
        else -> Upload(op, JSONObject(payload.decodeToString(1, payload.size)).getString("id"))
      }
    }

    fun readChunk(): ByteArray {
      val (kind, payload) = readApp()
      assertEquals(209, kind)
      assertEquals(HomeFileWire.Op.CHUNK.value, payload[0].toInt())
      return payload.copyOfRange(HomeFileWire.CHUNK_HEADER_BYTES, payload.size)
    }

    fun expectNoUpload(millis: Int) {
      other.soTimeout = millis
      assertThrows(SocketTimeoutException::class.java) {
        while (true) {
          val packet = read()
          if (packet.first == MirrorWireKind.PING.value) {
            send(header(MirrorWireKind.PONG.value, packet.second.size) + packet.second)
            continue
          }
          throw AssertionError("unexpected kind ${packet.first}")
        }
      }
    }

    override fun close() {
      client.close()
      other.close()
    }
  }

  private fun header(kind: Int, length: Int): ByteArray =
    ByteBuffer.allocate(14).put(kind.toByte()).putLong(0).put(0).putInt(length).array()

  private fun packet(kind: Int, payload: ByteArray): ByteArray = header(kind, payload.size) + payload

  private fun status(
    locked: Boolean = false,
    receive: Boolean = true,
    grant: String? = this.grant,
    filesOnly: Boolean = true,
  ): ByteArray {
    val json = JSONObject().put("locked", locked)
    if (filesOnly) json.put("filesOnly", 1)
    if (receive) json.put("hostFileReceive", 1)
    grant?.let { json.put("uploadGrant", it) }
    return packet(MirrorWireKind.WINDOW_LIST.value, json.toString().toByteArray())
  }

  private fun accept(id: String, window: Long): ByteArray = packet(
    MirrorWireKind.FILE.value,
    byteArrayOf(14) + JSONObject().put("id", id).put("window", window).toString().toByteArray(),
  )

  private fun ack(id: String, received: Long): ByteArray = packet(
    MirrorWireKind.FILE.value,
    byteArrayOf(16) + JSONObject().put("id", id).put("received", received).toString().toByteArray(),
  )

  private fun receipt(id: String): ByteArray = packet(
    MirrorWireKind.FILE.value,
    byteArrayOf(17) + JSONObject().put("id", id).put("verified", true)
      .put("savedFolder", "/Users/me/Downloads/AppShare").put("savedName", "file.bin").toString().toByteArray(),
  )

  private suspend fun Channel<HomeFilesEvent>.await(predicate: (HomeFilesEvent) -> Boolean): HomeFilesEvent =
    withTimeout(5_000) {
      while (true) {
        val event = receive()
        if (predicate(event)) return@withTimeout event
      }
      @Suppress("UNREACHABLE_CODE")
      error("no event")
    }
}
