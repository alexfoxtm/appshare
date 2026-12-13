package sill.android

import android.app.Activity
import android.widget.Button
import android.widget.TextView
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import sill.protocol.DesignTokens
import sill.protocol.MicPanel

/** S6/S7 token roles on the Galaxy session sheet, settings toggles and the mic row. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE)
class SettingsRolesTest {
    private val activity = Robolectric.buildActivity(Activity::class.java).setup().get()

    @Test fun toggleOnIsBrandTrackWithWhiteThumbAndOffIsTheControlOpenTrack() {
        assertEquals(DesignTokens.Fg.BRAND to DesignTokens.Fg.PRIMARY, SessionSheet.toggleColors(checked = true, enabled = true))
        assertEquals(DesignTokens.Bg.CONTROL_OPEN to DesignTokens.Gray.S200, SessionSheet.toggleColors(checked = false, enabled = true))
        assertEquals(DesignTokens.Bg.CONTROL_OPEN to DesignTokens.Gray.S200, SessionSheet.toggleColors(checked = true, enabled = false))
    }

    @Test fun disconnectFooterIsDestructiveSecondaryWithItsWord() {
        val sheet = SessionSheet(activity)
        sheet.settingsHeader("Mac") {}
        sheet.disconnectFooter("Disconnect") {}
        val footer = (0 until sheet.childCount).map(sheet::getChildAt).filterIsInstance<Button>().single { it.text == "Disconnect" }
        assertEquals(DesignTokens.Text.ERROR, footer.currentTextColor)
    }

    @Test fun sectionHeaderIsFootnoteSecondaryWithoutUppercase() {
        val header = SessionSheet(activity).caption("Input")
        assertEquals(DesignTokens.Text.SECONDARY, header.currentTextColor)
        assertFalse(header.isAllCaps)
        assertEquals(DesignTokens.TypeRole.FOOTNOTE_SP.toFloat(), header.textSize / activity.resources.displayMetrics.scaledDensity, 0.01f)
    }

    @Test fun micOnBadgeShowsItsWordOnlyWhileSharingIsOn() {
        assertEquals("Mic on", MicConsentRow.MIC_ON)
        val on = MicPanel("Share microphone", "The Mac is using this microphone.", consent = true, enabled = true)
        val off = on.copy(consent = false)
        val unavailable = on.copy(enabled = false)
        assertTrue(MicConsentRow.showsMicOn(on))
        assertFalse(MicConsentRow.showsMicOn(off))
        assertFalse(MicConsentRow.showsMicOn(unavailable))

        val row = MicConsentRow(activity, onConsent = {}, onChooseApp = {})
        row.render(on, chooseApp = false)
        assertTrue(badges(row).any { it.text == "Mic on" && it.visibility == android.view.View.VISIBLE })
        row.render(off, chooseApp = false)
        assertTrue(badges(row).none { it.text == "Mic on" && it.visibility == android.view.View.VISIBLE })
    }

    private fun badges(root: android.view.View): List<TextView> = when (root) {
        is android.view.ViewGroup -> (0 until root.childCount).flatMap { badges(root.getChildAt(it)) }
        is TextView -> listOf(root)
        else -> emptyList()
    }
}
