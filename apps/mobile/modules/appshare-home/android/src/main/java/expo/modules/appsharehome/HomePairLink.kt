package expo.modules.appsharehome

import sill.protocol.B64u
import sill.protocol.MacId
import java.io.ByteArrayOutputStream

internal val unsafeText = Regex("[\\p{Cc}\\p{Cf}\\p{Zl}\\p{Zp}]")
internal val token = Regex("[A-Za-z0-9_-]{1,96}")

internal fun canonicalBytes(value: String, length: Int): ByteArray {
  val bytes = requireNotNull(B64u.decode(value))
  require(bytes.size == length && B64u.encode(bytes) == value)
  return bytes
}

internal class HomePairLink(val id: String, val pin: ByteArray, val secret: ByteArray) {
  companion object {
    fun parse(text: String): HomePairLink {
      val prefix = "appshare://pair?"
      require(text.length <= 2048 && text.startsWith(prefix) && text.all { it.code in 33..126 })
      val fields = mutableMapOf<String, String>()
      for (item in text.drop(prefix.length).split('&')) {
        val parts = item.split('=')
        require(parts.size == 2 && parts[1].isNotEmpty() && parts[0] in setOf("v","m","k","s","p","n"))
        require(fields.put(parts[0], parts[1]) == null)
      }
      require(fields["v"] == "1")
      val port = fields.getValue("p")
      require(port.length <= 5 && port.toInt() in 1..65535 && port.toInt().toString() == port)
      fields["n"]?.let(::validateLabel)
      val pin = canonicalBytes(fields.getValue("k"), 32)
      val id = MacId.make(pin)
      require(id == fields["m"])
      return HomePairLink(id, pin, canonicalBytes(fields.getValue("s"), 16))
    }

    private fun validateLabel(encoded: String) {
      val allowed = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:"
      val bytes = ByteArrayOutputStream()
      var i = 0
      while (i < encoded.length) {
        val c = encoded[i++]
        if (c == '%') {
          val hex = encoded.substring(i, i + 2)
          require(hex.all { it in "0123456789ABCDEF" })
          val b = hex.toInt(16)
          require(b.toChar() !in allowed)
          bytes.write(b)
          i += 2
        } else {
          require(c in allowed)
          bytes.write(c.code)
        }
      }
      val name = bytes.toByteArray().decodeToString(throwOnInvalidSequence = true)
      require(name.codePointCount(0, name.length) <= 64 && !unsafeText.containsMatchIn(name))
    }
  }
}
