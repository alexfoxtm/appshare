package expo.modules.appsharelink

import android.content.Context
import expo.modules.kotlin.Promise
import expo.modules.kotlin.modules.Module
import expo.modules.kotlin.modules.ModuleDefinition
import java.util.UUID
import org.json.JSONArray
import org.json.JSONObject

private class LinkSessions(
  private val context: Context,
  private val emit: (Map<String, Any?>) -> Unit,
) {
  private data class Session(
    val transport: LinkTransport,
    val subscriptions: MutableMap<Int, String> = mutableMapOf(),
  )

  private val lock = Any()
  private val sessions = mutableMapOf<String, Session>()
  private val pending = mutableMapOf<String, MutableMap<Int, Promise>>()
  private var nextId = 0

  fun open(request: String, promise: Promise) {
    val json = try {
      JSONObject(request)
    } catch (_: Exception) {
      promise.resolve(envelope(false, "invalid-request"))
      return
    }
    val peer = json.optString("peer")
    val port = json.optInt("port", -1)
    val handle = json.optString("handle")
    val appId = json.optString("appId")
    val macKey = json.optString("macKey")
    val proofArray: JSONArray? = json.optJSONArray("proof")
    if (
      peer.isEmpty() || port !in 1..65535 || handle.isEmpty() || appId.isEmpty() ||
      macKey.isEmpty() || proofArray == null || proofArray.length() != 32
    ) {
      promise.resolve(envelope(false, "invalid-request"))
      return
    }
    val proof = ByteArray(32)
    for (index in 0 until 32) {
      val value = proofArray.optInt(index, -1)
      if (value !in 0..255) {
        promise.resolve(envelope(false, "invalid-request"))
        return
      }
      proof[index] = value.toByte()
    }
    val record = LinkPairings.load(context, appId)
    if (record == null || record.peer != peer) {
      promise.resolve(envelope(false, "not-paired"))
      return
    }
    if (!LinkTransport.equal(record.fingerprint, macKey)) {
      promise.resolve(envelope(false, "identity-mismatch"))
      return
    }
    val identity = LinkPairings.identity(record)
    if (identity == null) {
      promise.resolve(envelope(false, "not-paired"))
      return
    }
    val sessionId = UUID.randomUUID().toString()
    try {
      val transport = LinkTransport.open(
        port = port,
        proof = proof,
        expectedFingerprint = record.fingerprint,
        identity = identity,
        onFrame = { frame -> receive(sessionId, frame) },
        onEnd = { end(sessionId) },
      )
      synchronized(lock) {
        sessions[sessionId] = Session(transport)
        pending[sessionId] = mutableMapOf()
      }
      promise.resolve(
        envelope(
          true,
          extra = mapOf(
            "session" to sessionId,
            "macKey" to record.fingerprint,
            "port" to port,
            "handle" to handle,
          ),
        ),
      )
      // Published first, so an immediate EOF reaches this handle.
      transport.start()
    } catch (error: PinRefused) {
      promise.resolve(envelope(false, "identity-mismatch"))
    } catch (error: AlpnRefused) {
      promise.resolve(envelope(false, "alpn-refused"))
    } catch (error: IdentityUnverified) {
      promise.resolve(envelope(false, "identity-unverified"))
    } catch (error: java.net.SocketTimeoutException) {
      promise.resolve(envelope(false, "timeout"))
    } catch (error: java.net.ConnectException) {
      promise.resolve(envelope(false, "bridge-refused"))
    } catch (error: Exception) {
      promise.resolve(envelope(false, "tls-failed"))
    }
  }

  fun request(session: String, request: String, promise: Promise) {
    send(session, request, stream = false, promise = promise)
  }

  fun subscribe(session: String, subscription: String, request: String) {
    val json = try {
      JSONObject(request)
    } catch (_: Exception) {
      return
    }
    var id = -1
    synchronized(lock) {
      val entry = sessions[session]
      if (entry == null) {
        emit(
          mapOf(
            "session" to session,
            "subscription" to subscription,
            "event" to "{\"ok\":false,\"error\":\"session-closed\",\"end\":true}",
          ),
        )
        return
      }
      nextId += 1
      id = nextId
      entry.subscriptions[id] = subscription
    }
    try {
      sendFrame(
        session,
        JSONObject()
          .put("id", id)
          .put("method", json.optString("method"))
          .put("payload", json.opt("payload") ?: JSONObject.NULL)
          .put("stream", true),
      )
    } catch (_: Exception) {
      synchronized(lock) {
        sessions[session]?.subscriptions?.remove(id)
      }
      emit(
        mapOf(
          "session" to session,
          "subscription" to subscription,
          "event" to "{\"ok\":false,\"error\":\"session-closed\",\"end\":true}",
        ),
      )
    }
  }

  fun unsubscribe(session: String, subscription: String) {
    var id: Int? = null
    synchronized(lock) {
      val entry = sessions[session] ?: return
      val found = entry.subscriptions.entries.firstOrNull { it.value == subscription } ?: return
      id = found.key
      entry.subscriptions.remove(found.key)
    }
    val target = id ?: return
    sendFrame(session, JSONObject().put("id", target).put("cancel", true))
  }

  fun close(session: String, promise: Promise) {
    var entry: Session? = null
    var waiting: Map<Int, Promise> = emptyMap()
    synchronized(lock) {
      entry = sessions.remove(session)
      waiting = pending.remove(session) ?: emptyMap()
    }
    entry?.transport?.close()
    for (waitingPromise in waiting.values) {
      waitingPromise.resolve(envelope(false, "session-closed"))
    }
    promise.resolve(envelope(true))
  }

  private fun send(
    session: String,
    request: String,
    stream: Boolean,
    promise: Promise?,
  ): Int? {
    val json = try {
      JSONObject(request)
    } catch (_: Exception) {
      promise?.resolve(envelope(false, "invalid-request"))
      return null
    }
    synchronized(lock) {
      val entry = sessions[session]
      if (entry == null) {
        promise?.resolve(envelope(false, "session-closed"))
        return null
      }
      nextId += 1
      val id = nextId
      if (promise != null) pending[session]?.put(id, promise)
      val outgoing = JSONObject()
        .put("id", id)
        .put("method", json.optString("method"))
        .put("payload", json.opt("payload") ?: JSONObject.NULL)
      if (stream) outgoing.put("stream", true)
      try {
        entry.transport.send(outgoing.toString().toByteArray())
      } catch (_: Exception) {
        if (promise != null) pending[session]?.remove(id)
        promise?.resolve(envelope(false, "session-closed"))
        return null
      }
      return id
    }
  }

  private fun sendFrame(session: String, frame: JSONObject) {
    val transport = synchronized(lock) { sessions[session]?.transport } ?: return
    transport.send(frame.toString().toByteArray())
  }

  private fun receive(session: String, frame: ByteArray) {
    val json = try {
      JSONObject(String(frame))
    } catch (_: Exception) {
      return
    }
    val id = json.optInt("id", -1)
    if (id < 0) return
    var subscription: String? = null
    var promise: Promise? = null
    synchronized(lock) {
      subscription = sessions[session]?.subscriptions?.get(id)
      promise = pending[session]?.remove(id)
      if (json.optBoolean("end", false)) sessions[session]?.subscriptions?.remove(id)
    }
    val isEnd = json.optBoolean("end", false)
    val ok = if (json.has("ok")) json.optBoolean("ok") else isEnd
    val reply = JSONObject().put("ok", ok)
    json.opt("reply")?.let { reply.put("reply", it) }
    json.opt("error")?.let { reply.put("error", it) }
    if (isEnd) reply.put("end", true)
    val encoded = reply.toString()
    val target = promise
    if (target != null) {
      target.resolve(encoded)
    } else if (subscription != null) {
      emit(mapOf("session" to session, "subscription" to subscription, "event" to encoded))
    }
  }

  private fun end(session: String) {
    var waiting: Map<Int, Promise> = emptyMap()
    var transport: LinkTransport? = null
    var subscriptions: List<String> = emptyList()
    synchronized(lock) {
      val entry = sessions.remove(session)
      transport = entry?.transport
      subscriptions = entry?.subscriptions?.values?.toList() ?: emptyList()
      waiting = pending.remove(session) ?: emptyMap()
    }
    transport?.close()
    for (promise in waiting.values) {
      promise.resolve(envelope(false, "session-closed"))
    }
    for (subscription in subscriptions) {
      emit(
        mapOf(
          "session" to session,
          "subscription" to subscription,
          "event" to "{\"ok\":false,\"error\":\"session-closed\",\"end\":true}",
        ),
      )
    }
    emit(
      mapOf(
        "session" to session,
        "subscription" to "",
        "event" to "{\"ok\":false,\"error\":\"session-closed\",\"end\":true}",
      ),
    )
  }

  private fun envelope(ok: Boolean, error: String? = null, extra: Map<String, Any?> = emptyMap()): String {
    val json = JSONObject().put("ok", ok)
    if (error != null) json.put("error", error)
    for ((key, value) in extra) json.put(key, value)
    return json.toString()
  }
}

class AppShareLinkModule : Module() {
  private val sessions by lazy { LinkSessions(appContext.reactContext ?: throw IllegalStateException()) { payload -> sendEvent("onEvent", payload) } }

  override fun definition() = ModuleDefinition {
    Name("AppShareLink")
    Events("onEvent")

    AsyncFunction("open") { request: String, promise: Promise ->
      sessions.open(request, promise)
    }
    AsyncFunction("request") { session: String, request: String, promise: Promise ->
      sessions.request(session, request, promise)
    }
    Function("subscribe") { session: String, subscription: String, request: String ->
      sessions.subscribe(session, subscription, request)
    }
    Function("unsubscribe") { session: String, subscription: String ->
      sessions.unsubscribe(session, subscription)
    }
    AsyncFunction("close") { session: String, promise: Promise ->
      sessions.close(session, promise)
    }
  }
}
