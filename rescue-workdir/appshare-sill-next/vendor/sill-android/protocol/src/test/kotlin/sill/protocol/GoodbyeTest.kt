package sill.protocol

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull

class GoodbyeTest {
    @Test fun sleepNoticeKeepsAutomaticReconnect() {
        val sleep = assertNotNull(Goodbye.parse(
            """{"reason":"sleep","message":"The Mac went to sleep.","reconnect":true}""".toByteArray(),
        ))
        assertEquals("The Mac went to sleep." to true, sleep.describe("Mac mini", "Galaxy"))
    }
}
