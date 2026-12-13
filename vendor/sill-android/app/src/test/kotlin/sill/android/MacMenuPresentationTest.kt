package sill.android

import android.app.AlertDialog
import android.os.Looper
import android.view.ViewGroup
import android.widget.TextView
import androidx.core.view.descendants
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowAlertDialog
import sill.protocol.DeviceIdentity
import sill.protocol.Json
import sill.protocol.Session
import sill.protocol.SessionListener
import sill.protocol.Source
import sill.protocol.Target
import sill.protocol.WindowList
import sill.protocol.WindowPicker

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "w375dp-h720dp-mdpi")
class MacMenuPresentationTest {
    @Test fun emptyScopedEditReplyShowsReadableNoteAndBack() {
        // Attach the activity for dialogs without starting discovery or connecting to a host.
        val activity = Robolectric.buildActivity(MainActivity::class.java).get().apply {
            setTheme(android.R.style.Theme_Material_NoActionBar)
        }
        val scope = "00000000-0000-4000-8000-000000000001"
        lateinit var session: Session
        val listener = MainActivity::class.java
            .getDeclaredMethod("listenerFor", Long::class.javaPrimitiveType, Function0::class.java)
            .apply { isAccessible = true }
            .invoke(activity, 0L, { session }) as SessionListener
        session = Session(Target("127.0.0.1", 1, ByteArray(32)), DeviceIdentity.generate(),
            "Fixture viewer", "0.6.2", "0", listener)
        fun bind(field: String, value: Any) = MainActivity::class.java.getDeclaredField(field)
            .apply { isAccessible = true }.set(activity, value)
        bind("session", session)
        bind("listedSession", session)
        bind("windowList", WindowList("Fixture Mac", emptyList(), Source.Window(1), null, null,
            null, null, null, scopedWindow = true, scopedWindowSwitch = scope))
        fun reply(fields: Map<String, Any?>) {
            listener.onMacMenu(Json.bytes(WindowPicker.scopedPayload(fields, scope)))
            shadowOf(Looper.getMainLooper()).idle()
        }
        fun labels(dialog: AlertDialog) =
            (dialog.window!!.decorView as ViewGroup).descendants.filterIsInstance<TextView>()

        try {
            reply(mapOf("version" to 4, "app" to "Fixture app", "menus" to listOf(
                mapOf("id" to "42", "title" to "Edit", "submenu" to true))))
            MainActivity::class.java.getDeclaredMethod("openMenus").apply { isAccessible = true }.invoke(activity)
            labels(ShadowAlertDialog.getLatestAlertDialog()).single { it.text == "Edit  ›" }.performClick()

            val note = "Use the Mac for app-wide commands."
            reply(mapOf("version" to 4, "answering" to 1, "menu" to "42", "items" to emptyList<Any>(), "note" to note))
            val sheet = ShadowAlertDialog.getLatestAlertDialog()
            assertTrue(sheet.isShowing)
            assertTrue(labels(sheet).single { it.text == "Edit" }.isAccessibilityHeading)
            val message = labels(sheet).single { it.text == note }
            assertTrue(message.isShown)
            assertTrue(message.isEnabled)
            assertFalse(message.isClickable)
            val back = sheet.getButton(AlertDialog.BUTTON_NEGATIVE)
            assertEquals("Back", back.text.toString())
            back.performClick()
            assertFalse(sheet.isShowing)
            assertTrue(labels(ShadowAlertDialog.getLatestAlertDialog()).single { it.text == "Edit  ›" }.isClickable)
        } finally {
            ShadowAlertDialog.getLatestAlertDialog()?.dismiss()
            session.close()
        }
    }
}
