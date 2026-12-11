package expo.modules.appsharemirror

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Offline checks for the Android HEVC slice: kind 0/1 parsing and the
 * bounded queue policy. The fixture is a real 64x64 HEVC stream from
 * libx265, so the input is genuine wire-shaped data; this is not a hardware
 * decode and proves no Surface render. The MediaCodec boundary is compiled
 * against the Android SDK but needs a device to run.
 */
class MirrorHevcDecoderTest {
  // 64x64, 4-byte length prefixes: VPS, SPS, PPS as kind 0.
  private val kind0 =
      ("0403001740010c01ffff0408000003009fa800000300001eba024000274201010408000003009fa800000300001ea020" +
      "810596ea4932bc05a020000003002000000303c100074401c172b02240").hex()

  private val idrAccessUnit =
      ("000002ac2801af78a478473b0d5d1feea49bbdf10a0eb10d1aeb5c7c2155116aa3d255f9b9eedffba3cdd08464a2150c" +
      "61923dcf04751016b66d494056e6dd5e3dfec7a5a9828ed7fffe9361a86f4162856583b27b9c73f3d1295682c4741057" +
      "0cc1de62bc69138d61ef6b3f4979470e1dbe4376397193face940b04039f63b6717902dc53fa735e15e3227ef61bc1a4" +
      "b6eb27ec52f06402966cb22f1f5e735ea4138fb0a225b3e52394b31bd8a14c8324444551475d84a8ae03fa738928193a" +
      "853fba1419dd1a6c1bf779a34f0b5198556c8cd0403a76e4409ac7c448d821ced7f61246e1185d5f4f60db0d0113d133" +
      "5f18967d1f65355ef13ab4d9e52e50924d56cfdab83d361f088ed7afffd32e70b98b54edf2f56df0a7dc84182d2d3094" +
      "9367963bd7e8b4f604a1472f78925f3574cc50380fc2c69d4b83552502be4e826adab4f6fc8c63c916d2f3fe3edf2c7e" +
      "aca010e8a104ef34755a0d562a1c72a42e5ab5d1e34e72e555c54af0babd0837531fd78e00c7831eac7c60d2c8779937" +
      "c57a2de52190a97ae629d4d2fe43a07515d781a7bdc6f7a8b1738792fdf8d0685061f05abeba5d96357d8abeb35ddcad" +
      "6e1e17213fffb0ab2eab93f89cd36c829ebd56fc6e88e980e52dcd76d9d77d548649cdb320c021e5adc7416df6f25817" +
      "97df8f00024d41020b2c8b4db9a8f0f19e8ceb08fcd8762659cdb00cf67d78638d20fafad67ae706bdf8e5b163b54481" +
      "ba5552c86b4d41d7941c24f459827a92403bc2486df604fe668d0676baff0ea78012f0621167ee287eff062afe033c73" +
      "1af2371e734ebbd98133615bb5d91af18ee23c3525665a4aa26fcc43654bc9333bbd498e162cc30f0ee7bf95361f8953" +
      "2e45243a409a56a92186376273faa25feface8b44f57475e95e07ec074a2f65cb2fe6cb23278cf6327ad9e7e42a0e0d1" +
      "e4fa5c721db66b3b653f6b1dba8b5780").hex()

  private val pAccessUnit =
      ("000000180201d0294be10c6104ae1bc6225360cfc8098b342fddadc0").hex()

  private fun String.hex(): ByteArray =
    chunked(2).map { it.toInt(16).toByte() }.toByteArray()

  @Test
  fun parameterSetsFromKind0ConfigureTheStream() {
    val sets = MirrorHevcParameterSets.decode(kind0)!!
    assertEquals(4, sets.nalLength)
    assertEquals(3, sets.sets.size)
    assertTrue(MirrorHevcParameterSets.decode(kind0)!!.sameAs(sets))
    val sps = sets.sps()!!
    val size = MirrorHevc.spsSize(sps)!!
    assertEquals(64, size.width)
    assertEquals(64, size.height)
    assertEquals(64, size.codedWidth)
    assertEquals(64, size.codedHeight)
    val annexB = sets.annexB()
    assertArrayEquals(MirrorHevc.START_CODE, annexB.copyOfRange(0, 4))
    assertTrue(annexB.size > sps.size)
  }

  @Test
  fun malformedParameterSetsKeepThePreviousStream() {
    assertNull(MirrorHevcParameterSets.decode(ByteArray(0)))
    assertNull(MirrorHevcParameterSets.decode(kind0 + byteArrayOf(0)))
    assertNull(MirrorHevcParameterSets.decode(kind0.copyOf(kind0.size - 1)))
    assertNull(MirrorHevcParameterSets.decode(byteArrayOf(4, 0)))
    assertNull(MirrorHevcParameterSets.decode(kind0.copyOf().also { it[0] = 5 }))
    assertNull(MirrorHevc.spsSize(byteArrayOf(0x42, 0x01, 0x01)))
  }

  @Test
  fun accessUnitsConvertAndOnlyIrapCountsAsKeyframe() {
    val annexB = MirrorHevc.toAnnexB(idrAccessUnit, 4)!!
    assertArrayEquals(MirrorHevc.START_CODE, annexB.copyOfRange(0, 4))
    assertTrue(MirrorHevc.hasIrap(idrAccessUnit, 4))
    assertFalse(MirrorHevc.hasIrap(pAccessUnit, 4))
    assertNull(MirrorHevc.toAnnexB(idrAccessUnit.copyOf(idrAccessUnit.size - 1), 4))
    assertFalse(MirrorHevc.hasIrap(idrAccessUnit.copyOf(idrAccessUnit.size - 1), 4))
    assertNull(MirrorHevc.toAnnexB(idrAccessUnit, 5))
  }

  @Test
  fun queueWaitsForKeyframeAndDropsOverflow() {
    val queue = AccessUnitQueue(capacity = 3)
    assertEquals(AccessUnitQueue.Offer.DROPPED_WHILE_WAITING, queue.offer(AccessUnit(byteArrayOf(1), false, 1)))
    assertNull(queue.poll(0))
    assertEquals(AccessUnitQueue.Offer.QUEUED, queue.offer(AccessUnit(byteArrayOf(2), true, 2)))
    assertFalse(queue.needKeyframe)
    assertEquals(2L, queue.poll(0)!!.presentationUs)
    repeat(3) { assertEquals(AccessUnitQueue.Offer.QUEUED, queue.offer(AccessUnit(byteArrayOf(3), false, 3))) }
    assertEquals(AccessUnitQueue.Offer.OVERFLOW, queue.offer(AccessUnit(byteArrayOf(4), false, 4)))
    assertTrue(queue.needKeyframe)
    assertNull(queue.poll(0))
    assertEquals(5, queue.dropped)
    queue.onParameterSets()
    assertNull(queue.poll(0))
  }

  private fun wire(kind: Int, keyframe: Boolean, payload: ByteArray): ByteArray {
    val out = ByteArray(MirrorStreamMessage.HEADER_LENGTH + payload.size)
    out[0] = kind.toByte()
    out[9] = if (keyframe) 1 else 0
    out[10] = (payload.size ushr 24).toByte()
    out[11] = (payload.size ushr 16).toByte()
    out[12] = (payload.size ushr 8).toByte()
    out[13] = payload.size.toByte()
    payload.copyInto(out, MirrorStreamMessage.HEADER_LENGTH)
    return out
  }

  @Test
  fun wireHeaderCarriesTheAuthoritativeKeyframeBit() {
    val keyframe = MirrorStreamMessage.parse(wire(1, true, idrAccessUnit))!!
    assertEquals(1, keyframe.kind)
    assertTrue(keyframe.keyframe)
    assertArrayEquals(idrAccessUnit, keyframe.payload)
    val delta = MirrorStreamMessage.parse(wire(1, false, pAccessUnit))!!
    assertFalse(delta.keyframe)
    assertArrayEquals(pAccessUnit, delta.payload)
    assertNull(MirrorStreamMessage.parse(wire(1, true, idrAccessUnit).copyOf(idrAccessUnit.size)))
    assertNull(MirrorStreamMessage.parse(ByteArray(13)))
  }
}
