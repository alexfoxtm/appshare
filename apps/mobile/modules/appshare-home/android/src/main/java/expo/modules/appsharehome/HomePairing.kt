package expo.modules.appsharehome

import expo.modules.appsharenetwork.LanEnrollment
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.selects.select
import kotlinx.coroutines.withContext
import sill.protocol.B64u
import sill.protocol.Crypto
import sill.protocol.Json
import sill.protocol.LanCompareCode
import sill.protocol.PairingProof

internal fun checkedResult(
  bytes: ByteArray, link: HomePairLink, device: ByteArray, expected: ByteArray, matches: (ByteArray) -> Boolean,
): HomeRecord {
  require(bytes.size in 1..4096)
  val body = bytes.decodeToString(throwOnInvalidSequence = true)
  var quoted = false
  var escaped = false
  body.forEach { c ->
    if (quoted) require(c.code >= 32)
    if (escaped) escaped = false
    else if (c == '\\' && quoted) escaped = true
    else if (c == '"') quoted = !quoted
  }
  val fields = Json.parse(body) as Map<*, *>
  if (fields["ok"] == false) throw HomeFailure(when (fields["reason"]) {
    "code" -> "wrong-code"
    "closed", "expired" -> "expired"
    "busy" -> "busy"
    "locked" -> "locked"
    else -> "declined"
  })
  require(fields.keys.all { it in setOf("ok", "compared", "macID", "proof", "name", "recognitionKey") })
  require(fields["ok"] == true && fields["compared"] == true && fields["macID"] == link.id)
  val proof = canonicalBytes(fields["proof"] as String, 32)
  try { require(Crypto.equal(proof, expected)) } finally { proof.fill(0) }
  val recognition = fields["recognitionKey"] as String
  require(matches(canonicalBytes(recognition, 32)))
  val label = if ("name" in fields) fields["name"] as String else ""
  require(label.encodeToByteArray(throwOnInvalidSequence = true).size <= 4096)
  return HomeRecord(link.id, B64u.encode(link.pin), homeName(label), recognition, B64u.encode(device))
}

internal fun homeName(label: String) =
  label.replace(unsafeText, " ").trim().takeIf { it.isNotEmpty() && it.length <= 64 } ?: "Mac"

internal class HomePairing(
  private val store: HomePairingStore,
  private val service: LanEnrollment.Service,
  private val deadline: Long,
  private val owned: () -> Boolean,
) {
  private val active = AtomicBoolean(true)
  private val channel = AtomicReference<LanEnrollment.Channel?>()
  private val vote = CompletableDeferred<Boolean>()
  private val answering = AtomicBoolean(false)
  private val gate = Any()
  @Volatile var uncertain = false
    private set

  fun vote(matches: Boolean) {
    if (!vote.isCompleted) {
      // The Mac may commit first. A lost result never proves that it rolled back.
      uncertain = matches
      vote.complete(matches)
    }
  }

  fun cancel() {
    synchronized(gate) { active.set(false) }
    vote.cancel()
    channel.getAndSet(null)?.let { stream -> CoroutineScope(Dispatchers.IO).launch { stream.close() } }
  }

  private fun current() = active.get() && owned() && deadline - System.nanoTime() > 0 && service.isCurrent

  suspend fun redeem(link: HomePairLink, compare: (String) -> Unit, waiting: () -> Unit) =
    withContext(Dispatchers.IO) {
      var expected = ByteArray(0)
      try {
        val admission = store.prepare(link.id, link.pin, null, ::current)
        val device = admission.identity.fingerprint
        check(current())
        val stream = service.channel(link.pin, admission.identity, deadline, ::current)
        channel.set(stream)
        check(current())
        stream.open()
        val proof = PairingProof.deviceProof(link.secret, device, link.pin)
        expected = PairingProof.macProof(link.secret, link.pin, device)
        link.secret.fill(0)
        val request = Json.bytes(mapOf("v" to 1, "method" to "qr", "proof" to B64u.encode(proof),
          "name" to "Device", "compare" to true))
        proof.fill(0)
        try { stream.send(request) } finally { request.fill(0) }
        val record = coroutineScope {
          val incoming = async(Dispatchers.IO) {
            val bytes = stream.receive()
            val started = answering.get()
            try {
              val result = checkedResult(bytes, link, device, expected, service::matches)
              if (!started) throw HomeFailure("unconfirmed")
              result
            } finally { bytes.fill(0) }
          }
          try {
            withContext(Dispatchers.Main) {
              check(current() && !incoming.isCompleted)
              compare(LanCompareCode.code(expected))
            }
            val accepted = select<Boolean> {
              incoming.onAwait { throw HomeFailure("unconfirmed") }
              vote.onAwait { it }
            }
            if (!accepted) throw HomeFailure("declined")
            withContext(Dispatchers.Main) { check(current()); waiting() }
            stream.checkCurrent()
            check(current() && !incoming.isCompleted)
            answering.set(true)
            stream.send(Json.bytes(mapOf("v" to 1, "accepted" to true)))
            incoming.await()
          } finally {
            if (!incoming.isCompleted) stream.close()
          }
        }
        stream.checkCurrent()
        store.save(admission, record) {
          stream.checkCurrent()
          synchronized(gate) {
            current() && service.matches(canonicalBytes(record.recognition, 32))
          }
        }
        check(current())
        link.id
      } finally {
        expected.fill(0)
        link.secret.fill(0)
        channel.getAndSet(null)?.close()
      }
    }
}
