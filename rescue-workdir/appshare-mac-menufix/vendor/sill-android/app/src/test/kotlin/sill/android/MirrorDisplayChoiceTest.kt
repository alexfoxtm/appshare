package sill.android

import org.junit.Assert.assertEquals
import org.junit.Test
import sill.protocol.WindowList

class MirrorDisplayChoiceTest {
    @Test fun onlyExplicitVirtualRoleOffersVirtualDisplay() {
        val screen = "00000000-0000-4000-8000-000000000002"
        val virtual = "00000000-0000-4000-8000-000000000003"
        val legacy = "00000000-0000-4000-8000-000000000004"
        val unknown = "00000000-0000-4000-8000-000000000005"
        val json = """{"active":{"desktop":{}},"scopedWindow":true,"windows":[],"viewerModes":{"generation":"00000000-0000-4000-8000-000000000001","offered":["mirror"],"active":"mirror","mirror":{"display":"$screen","displays":[{"id":"$screen","name":"Virtual Display","role":"screen"},{"id":"$virtual","name":"Studio","role":"virtual"},{"id":"$legacy","name":"AppShare"},{"id":"$unknown","name":"Mirage","role":"mirage"}],"canControl":false}}}"""
        val mirror = WindowList.parse(json.toByteArray())!!.viewerModes!!.mirror!!
        val (screenDisplay, virtualDisplay, legacyDisplay, unknownDisplay) = mirror.displays

        assertEquals(listOf("screen", "virtual", null, "mirage"), mirror.displays.map { it.role })
        assertEquals(listOf(screenDisplay, virtualDisplay), mirrorDisplayTargets(mirror.displays, screen))
        assertEquals(listOf(screenDisplay, virtualDisplay), mirrorDisplayTargets(mirror.displays, virtual))
        assertEquals(listOf(screenDisplay, null), mirrorDisplayTargets(listOf(screenDisplay), screen))
        assertEquals(listOf(legacyDisplay, null), mirrorDisplayTargets(listOf(legacyDisplay), legacy))
        assertEquals(listOf(unknownDisplay, null), mirrorDisplayTargets(listOf(unknownDisplay), unknown))
    }
}
