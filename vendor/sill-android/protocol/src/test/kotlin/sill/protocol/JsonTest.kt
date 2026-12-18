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

    @Test fun rawControlCharactersInStringsAreRefused() {
        for (code in 0x00..0x1F) {
            val bad = "\"x" + code.toChar() + "y\""
            assertFailsWith<Json.ParseError>("U+%04X".format(code)) { Json.parse(bad) }
            assertNull(Json.parseObject("{\"a\":$bad}".toByteArray()))
        }
        // The escaped form is still valid JSON.
        assertEquals("\u0001", Json.parse("\"\\u0001\""))
    }

    @Test fun loneSurrogatesAreRefused() {
        for (bad in listOf(
            "\"\\ud800\"",           // high surrogate, nothing after it
            "\"\\ud800x\"",          // high surrogate followed by a raw character
            "\"\\ud800\\u0041\"",    // high surrogate followed by a non-low escape
            "\"\\ud800\\ud800\"",    // two high surrogates
            "\"\\udc00x\"",          // lone low surrogate
            "\"\\udfff\"",           // lone low surrogate
        )) {
            assertFailsWith<Json.ParseError>(bad) { Json.parse(bad) }
            assertNull(Json.parseObject("{\"a\":$bad}".toByteArray()))
        }
        assertEquals("\uD83D\uDE00", Json.parse("\"\\ud83d\\ude00\""))
    }

    @Test fun nonJsonNumbersAreRefused() {
        for (bad in listOf(
            "01", "-01", "00", "1.", "-1.", "1.e5", "1e", "1e+", "1e-", "-", "1-2", "1+2",
        )) {
            assertFailsWith<Json.ParseError>(bad) { Json.parse(bad) }
            assertNull(Json.parseObject("{\"a\":$bad}".toByteArray()))
        }
    }

    @Test fun jsonNumbersStillParse() {
        assertEquals(0L, Json.parse("0"))
        assertEquals(0L, Json.parse("-0"))
        assertEquals(123L, Json.parse("123"))
        assertEquals(-123L, Json.parse("-123"))
        assertEquals(1.5, Json.parse("1.5"))
        assertEquals(-2.5e-3, Json.parse("-2.5e-3"))
        assertEquals(1e10, Json.parse("1e10"))
        assertEquals(mapOf("a" to 1L), Json.parseObject("{\"a\":1}".toByteArray()))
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
