package expo.modules.appsharehome

import expo.modules.appsharenetwork.NetworkPairingHome
import expo.modules.appsharenetwork.PairingGate
import expo.modules.appsharenetwork.PairingRefused
import sill.protocol.B64u

/** Saves a Mac paired over AppShare Network in the list Wi-Fi pairing uses. */
internal class HomeNetworkPairing(private val store: HomePairingStore) : NetworkPairingHome {
  override fun check(macID: String, pin: ByteArray, node: String) = typed { store.check(macID, pin, node) }

  override fun admit(macID: String, pin: ByteArray, node: String, gate: PairingGate): NetworkPairingHome.Admission {
    val pinned = pin.copyOf()
    val admission = typed { store.prepare(macID, pinned, node, gate::isOpen) }
    return object : NetworkPairingHome.Admission {
      override val identity get() = admission.identity

      // The store's generation makes this one use: any change to the list, even this save, ends it.
      override fun save(name: String, recognitionKey: ByteArray) {
        // A name cut inside an emoji would not read back as it was written.
        val whole = name.encodeToByteArray().decodeToString()
        val record = HomeRecord(macID, B64u.encode(pinned), homeName(whole), B64u.encode(recognitionKey),
          B64u.encode(admission.identity.fingerprint), node)
        store.save(admission, record, gate::commit)
      }
    }
  }

  private fun <T> typed(work: () -> T): T = try {
    work()
  } catch (error: Exception) {
    throw PairingRefused(when ((error as? HomeFailure)?.code) {
      "duplicate" -> PairingRefused.DUPLICATE
      "re-pair-required" -> PairingRefused.RE_PAIR_REQUIRED
      else -> PairingRefused.UNAVAILABLE
    })
  }
}
