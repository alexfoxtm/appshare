package expo.modules.appsharenetwork

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.B64u
import sill.protocol.Crypto
import sill.protocol.PairingCompareCode
import sill.protocol.PairingPAKE
import sill.protocol.PairingProof
import sill.protocol.X25519

/**
 * The host's own vectors (`PairingCompareTest`, `PairingPAKETest` at
 * 612a9efd), so the port computes the same six digits and PAKE keys.
 */
class PairingVectorsTest {
  private fun hex(s: String): ByteArray =
    ByteArray(s.length / 2) { s.substring(2 * it, 2 * it + 2).toInt(16).toByte() }

  private fun hex(b: ByteArray): String = b.joinToString("") { "%02x".format(it) }

  private val fpMac = Crypto.sha256("mac".toByteArray())
  private val fpDev = Crypto.sha256("device".toByteArray())

  @Test
  fun sixDigitsMatchTheMacsVectors() {
    val codeM = B64u.decode("-7kvSKdxvtpIFaXurKP96UhSogAKaaVG2BG72kIQK2g")!!
    val qrM = B64u.decode("qmPMlyFxTkSyp1DrNlbTuEf-JUcsJX7eNopZcfIGrBg")!!
    assertEquals("396987", PairingCompareCode.code(codeM))
    assertEquals("679739", PairingCompareCode.code(qrM))

    val key = hex("ee43a926de24b62256f8cf091037fab7a7d869c0d01cf665f66a867ee13ffa83")
    assertEquals(B64u.encode(codeM), B64u.encode(PairingProof.macProof(key, fpMac, fpDev)))
  }

  @Test
  fun saveRulesFollowTheMethodAndTheComparison() {
    assertFalse(PairingCompareCode.deviceMaySave("qr", compared = false))
    assertTrue(PairingCompareCode.deviceMaySave("qr", compared = true))
    assertFalse(PairingCompareCode.deviceMaySave("code", compared = false))
    assertTrue(PairingCompareCode.deviceMaySave("code", compared = true))
    assertEquals(listOf("396", "987"), PairingCompareCode.tileGroups("396987"))
  }

  @Test
  fun x25519IsRfc7748() {
    val a = hex("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")
    val nine = byteArrayOf(9) + ByteArray(31)
    assertEquals(
      "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a",
      hex(X25519.scalarMult(a, nine)),
    )
  }

  @Test
  fun pakeGeneratorAndKeysMatchTheSwiftVectors() {
    val g = PairingPAKE.generator("482913", fpDev, fpMac)!!
    assertEquals("b507ddfd96518a6664f74fc586016ed6893df2782a4d76090ce600b18df7c74b", hex(g))
    assertTrue(PairingPAKE.onCurve(g))

    val transcript = PairingPAKE.transcript(fpDev, fpMac, ByteArray(32) { 0x11 }, ByteArray(32) { 0x22 })
    val (device, mac) = PairingPAKE.keys(ByteArray(32) { it.toByte() }, transcript)!!
    assertEquals("59c19b73d581b49276315897ddf4becfb8e036bf3d887eac99082480c897a4e7", hex(device))
    assertEquals("836a58afa80f1b6e939fb1360cc60022f74c10d47329e39a31ce141ce259e979", hex(mac))
    assertEquals("590484", PairingCompareCode.code(mac))
  }
}
