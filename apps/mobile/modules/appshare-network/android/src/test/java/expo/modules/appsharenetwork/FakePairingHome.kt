package expo.modules.appsharenetwork

import sill.protocol.DeviceIdentity

/** A saved-Mac list that keeps the [NetworkPairingHome] contract and can be held at each step. */
internal class FakePairingHome(
  private val identity: DeviceIdentity = DeviceIdentity.generate(),
) : NetworkPairingHome {
  data class Row(val macID: String, val node: String, val name: String)

  val rows = mutableListOf<Row>()
  var checks = 0
  var admissions = 0
  var duringCheck: () -> Unit = {}
  var duringAdmit: () -> Unit = {}
  var beforeCommit: () -> Unit = {}
  var afterCommit: () -> Unit = {}

  override fun check(macID: String, pin: ByteArray, node: String) {
    checks++
    duringCheck()
  }

  override fun admit(macID: String, pin: ByteArray, node: String, gate: PairingGate): NetworkPairingHome.Admission {
    duringAdmit()
    if (!gate.isOpen) throw PairingRefused(PairingRefused.UNAVAILABLE)
    admissions++
    return object : NetworkPairingHome.Admission {
      override val identity = this@FakePairingHome.identity

      override fun save(name: String, recognitionKey: ByteArray) {
        beforeCommit()
        check(gate.commit())
        afterCommit()
        rows += Row(macID, node, name)
      }
    }
  }
}
