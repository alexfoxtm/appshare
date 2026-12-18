package sill.protocol

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull

class JsonTest {
    @Test fun unicodeEscapesNeedExactlyFourHexDigits() {
        for (bad in listOf(
            "\"\\uZZZZ\"",
            "\"\\u+041\"",
            "\"\\u-041\"",
            "\"\\u12",
            "\"\\u12\"",
        )) {
            assertFailsWith<Json.ParseError> { Json.parse(bad) }
            assertNull(Json.parseObject(bad.toByteArray()))
        }
    }

    @Test fun validEscapesDecodeAsBefore() {
        assertEquals("A", Json.parse("\"\\u0041\""))
        assertEquals("\u00ff", Json.parse("\"\\u00ff\""))
        assertEquals("\u00FF", Json.parse("\"\\u00FF\""))
        assertEquals("\uD83D\uDE00", Json.parse("\"\\uD83D\\uDE00\""))
        assertEquals("\"", Json.parse("\"\\\"\""))
        assertEquals("\\", Json.parse("\"\\\\\""))
        assertEquals("/", Json.parse("\"\\/\""))
        assertEquals("\b", Json.parse("\"\\b\""))
        assertEquals("\u000C", Json.parse("\"\\f\""))
        assertEquals("\n", Json.parse("\"\\n\""))
        assertEquals("\r", Json.parse("\"\\r\""))
        assertEquals("\t", Json.parse("\"\\t\""))
        assertEquals(mapOf("k" to "A"), Json.parseObject("{\"k\":\"\\u0041\"}".toByteArray()))
    }
}
