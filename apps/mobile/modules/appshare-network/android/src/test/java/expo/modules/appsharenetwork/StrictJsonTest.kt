package expo.modules.appsharenetwork

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test
import sill.protocol.Json

/** The request boundary is strict: a repeated key is ambiguous and refused. */
class StrictJsonTest {
  @Test
  fun duplicateKeysAreRejected() {
    assertThrows(Json.ParseError::class.java) { Json.parse("""{"op":"status","op":"dial"}""") }
    assertThrows(Json.ParseError::class.java) { Json.parse("""{"a":{"b":1,"b":2}}""") }
    assertThrows(Json.ParseError::class.java) { Json.parse("""[{"x":1,"x":1}]""") }
  }

  @Test
  fun ordinaryObjectsStillParse() {
    val map = Json.parse("""{"op":"status","peers":[{"id":"n","online":true}]}""") as Map<*, *>
    assertEquals("status", map["op"])
  }
}
