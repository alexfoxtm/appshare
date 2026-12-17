package sill.android

import android.app.AlertDialog
import android.content.Context
import android.graphics.drawable.GradientDrawable
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import sill.protocol.DesignTokens

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE)
class GalaxyChromeTest {
    @Test fun dialogUsesDarkPaletteUnlessExplicitlyOverridden() {
        RuntimeEnvironment.getApplication()
            .getSharedPreferences("viewerAppearance", Context.MODE_PRIVATE)
            .edit().putString("selection", "LIGHT").commit()

        val activity = Robolectric.buildActivity(MainActivity::class.java).get().apply {
            setTheme(android.R.style.Theme_Material_NoActionBar)
        }
        assertEquals(DesignTokens.Palette.light, activity.viewerPalette())

        fun dialog() = AlertDialog.Builder(activity)
            .setTitle("Options")
            .setNegativeButton("Cancel", null)
            .create()

        val darkDialog = dialog()
        try {
            GalaxyChrome.show(darkDialog)
            assertPalette(DesignTokens.Palette.dark, darkDialog)
        } finally {
            darkDialog.dismiss()
        }

        val lightDialog = dialog()
        try {
            GalaxyChrome.show(lightDialog, palette = DesignTokens.Palette.light)
            assertPalette(DesignTokens.Palette.light, lightDialog)
        } finally {
            lightDialog.dismiss()
        }
    }

    private fun assertPalette(palette: DesignTokens.Palette, dialog: AlertDialog) {
        val background = dialog.window!!.decorView.background as GradientDrawable
        assertEquals("Dialog surface", palette.bgSurface, background.color!!.defaultColor)
        assertEquals("Cancel text", palette.textPrimary,
            dialog.getButton(AlertDialog.BUTTON_NEGATIVE).textColors.defaultColor)
    }
}
