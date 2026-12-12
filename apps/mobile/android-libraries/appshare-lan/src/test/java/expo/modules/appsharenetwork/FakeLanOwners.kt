package expo.modules.appsharenetwork

internal fun LanOwner.copy(
  macID: String = this.macID,
  name: String = this.name,
  fingerprint: ByteArray = this.fingerprint,
  recognitionKey: ByteArray = this.recognitionKey,
  nodeID: String? = this.nodeID,
) = LanOwner(macID, name, fingerprint, recognitionKey, nodeID)

internal class FakeLanOwners(
  initial: LanOwner? = null,
  private val read: (() -> LanOwner?)? = null,
) : LanOwnerSource {
  @Volatile private var current = initial

  override fun currentOwners() = listOfNotNull(current)

  override fun refreshOwners() {
    if (read != null) publish(read())
  }

  fun publish(next: LanOwner?) {
    if (current !== next) current?.revoke()
    current = next
  }
}
