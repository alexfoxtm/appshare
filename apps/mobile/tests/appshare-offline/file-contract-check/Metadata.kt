package expo.modules.appsharehome

fun main() {
  val g = FileSelectionGate()
  g.onForeground()
  val first = requireNotNull(g.beginSource())
  val selection = requireNotNull(g.sourcePicked(first, "AppShare-check.txt", FILE_SEND_MAX_BYTES))
  check(!g.canOpenSource(first))
  check(g.approveSource(first) && g.canOpenSource(first))
  check(g.finish(first))
  val destination = requireNotNull(g.beginDestination(FILE_RECEIVE_MAX_BYTES))
  val receive = requireNotNull(g.destinationPicked(destination, "receipt.txt"))
  check(g.canWriteDestination(destination))
  g.onBackground()
  check(!g.canWriteDestination(destination))
  g.onForeground()
  check(g.beginDestination(FILE_RECEIVE_MAX_BYTES + 1) == null)
  val other = requireNotNull(g.beginSource())
  check(g.sourcePicked(other, "too-large.txt", FILE_SEND_MAX_BYTES + 1) == null)
  check(g.sourcePicked(first, "late.txt", 5) == null)
  println(listOf(selection.name,selection.size,receive.name,receive.size).joinToString(" "))
}
