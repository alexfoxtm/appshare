package expo.modules.appsharemirror

import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener

/**
 * `org.json` accepts duplicate names, comments, unquoted strings and trailing
 * data. This verifies that a parsed value is exactly the JSON text it came
 * from, including each object's member count, so a duplicate key cannot be
 * read as a second value and trailing data cannot be ignored.
 */
internal object TerminalJson {
  /**
   * The deepest nesting any host JSON this module reads may have before it is
   * parsed. `org.json` parses objects and arrays by recursion, so depth is JVM
   * stack depth and a deep text is a `StackOverflowError` (an `Error`, which no
   * reader's `catch (_: Exception)` takes) before any depth check on the parsed
   * value can run. Every reader's own exact depth check still runs after.
   */
  const val MAX_WIRE_DEPTH = 8

  // The final quote is part of the match, exactly as in MirrorTransport's windowString:
  // without it the closing quote is left for the colon check and every catalog fails.
  private val stringToken =
    Regex(""""(?:[^"\\\x00-\x1f]|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*+"""")

  /**
   * True when [text] nests objects and arrays no deeper than [maxDepth]. It
   * reads the raw text without building anything, skipping strings and their
   * escapes the way JSON does, so it runs before `JSONObject`/`JSONArray` and
   * costs one pass. Malformed text is not its business: the parser rejects it.
   */
  fun depthWithin(text: String, maxDepth: Int = MAX_WIRE_DEPTH): Boolean {
    var depth = 0
    var index = 0
    var inString = false
    while (index < text.length) {
      val c = text[index]
      if (inString) {
        when (c) {
          // One escaped character; for \u the four hex digits follow as ordinary characters.
          '\\' -> index++
          '"' -> inString = false
        }
      } else {
        when (c) {
          '"' -> inString = true
          '{', '[' -> if (++depth > maxDepth) return false
          '}', ']' -> depth--
        }
      }
      index++
    }
    return true
  }

  fun requireConforming(text: String, value: Any, maxDepth: Int = 6) {
    var offset = 0

    fun whitespace() {
      while (offset < text.length && text[offset] in " \t\r\n") offset++
    }

    fun consume(token: String) {
      whitespace()
      require(text.startsWith(token, offset))
      offset += token.length
    }

    fun string(): String {
      whitespace()
      val match = requireNotNull(stringToken.matchAt(text, offset))
      offset = match.range.last + 1
      return match.value
    }

    fun check(value: Any, depth: Int) {
      require(depth <= maxDepth)
      when (value) {
        is JSONObject -> {
          consume("{")
          repeat(value.length()) { index ->
            if (index > 0) consume(",")
            val key = JSONTokener(string()).nextValue() as String
            consume(":")
            check(value.get(key), depth + 1)
          }
          consume("}")
        }
        is JSONArray -> {
          consume("[")
          repeat(value.length()) { index ->
            if (index > 0) consume(",")
            check(value.get(index), depth + 1)
          }
          consume("]")
        }
        is String -> string()
        is Int, is Long, is Boolean -> consume(value.toString())
        else -> throw IllegalArgumentException("unsupported JSON value")
      }
    }

    check(value, 0)
    whitespace()
    require(offset == text.length)
  }

  fun string(value: JSONObject, key: String): String =
    value.get(key) as? String ?: throw IllegalArgumentException(key)

  fun int(value: JSONObject, key: String): Int {
    val raw = value.get(key)
    require(raw is Int || raw is Long)
    val number = (raw as Number).toLong()
    require(number in Int.MIN_VALUE..Int.MAX_VALUE)
    return number.toInt()
  }

  fun boolean(value: JSONObject, key: String): Boolean =
    value.get(key) as? Boolean ?: throw IllegalArgumentException(key)

  fun keys(value: JSONObject): Set<String> = value.keys().asSequence().toSet()
}
