package sill.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class VideoDecoderTest {
    @Test fun startedDecoderIsPublishedOnlyForItsOwnGeneration() {
        val events = mutableListOf<String>()
        val opened = openDecoderCandidate(
            create = { events += "create"; "live" },
            configure = { _ -> events += "configure" },
            start = { _ -> events += "start" },
            release = { events += "release-$it" },
        )
        check(opened is DecoderOpen.Started)
        assertEquals("live", opened.codec)
        assertEquals(listOf("create", "configure", "start"), events)
        assertTrue(ownsDecoderOutput(7, 7, opened.codec, opened.codec))
        assertFalse(ownsDecoderOutput(8, 7, opened.codec, opened.codec))
        assertFalse(ownsDecoderOutput(7, 7, "other", opened.codec))
        assertFalse(ownsDecoderOutput(7, 7, null, opened.codec))
    }

    @Test fun configureOrStartFailureReleasesTheCodecBeforeTheNextCandidate() {
        val events = mutableListOf<String>()
        val configureFailed = openDecoderCandidate(
            create = { events += "create-a"; "a" },
            configure = { _ -> events += "configure-a"; throw IllegalStateException("configure") },
            start = { _ -> events += "start-a" },
            release = { events += "release-$it" },
        )
        assertTrue(configureFailed is DecoderOpen.Refused)
        val startFailed = openDecoderCandidate(
            create = { events += "create-b"; "b" },
            configure = { _ -> events += "configure-b" },
            start = { events += "start-b"; throw IllegalStateException("start") },
            release = { events += "release-$it" },
        )
        assertTrue(startFailed is DecoderOpen.Refused)
        assertEquals(
            listOf(
                "create-a", "configure-a", "release-a",
                "create-b", "configure-b", "start-b", "release-b",
            ),
            events,
        )
        assertFalse(ownsDecoderOutput(1, 1, null, "a"))
        assertFalse(ownsDecoderOutput(1, 1, null, "b"))
    }
}
