package sill.android

import android.app.Activity
import android.graphics.Insets
import android.graphics.Rect
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.TextView
import androidx.window.layout.FoldingFeature
import com.termux.terminal.TerminalEmulator
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import sill.protocol.DesignTokens
import sill.protocol.DeviceIdentity
import sill.protocol.Kind
import sill.protocol.MacTerminal
import sill.protocol.MessageReader
import sill.protocol.PairedMac
import sill.protocol.Session
import sill.protocol.SessionListener
import sill.protocol.Source
import sill.protocol.Target
import sill.protocol.WindowList
import java.io.OutputStream
import java.nio.ByteBuffer
import java.util.UUID
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "ldltr-w1000dp-h750dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class MacTerminalPaneTest {
    @Test fun visibleShellSurvivesStoreRecreationButHideAndReplacingPairingDisarmIt() {
        val context = RuntimeEnvironment.getApplication()
        val mac = PairedMac("fixture-mac", "Synthetic Mac", ByteArray(32) { 1 }, null)
        val other = PairedMac("other-mac", "Synthetic Mac", ByteArray(32) { 2 }, null)
        val token = UUID.randomUUID()
        val store = Store(context)
        store.save(mac, newPairing = true)
        store.save(other, newPairing = true)
        assertTrue(store.saveTerminalSession(mac, token, visible = true))

        val recreated = Store(context)
        assertEquals(token, recreated.terminalSession(mac, visibleOnly = true))
        assertNull(recreated.terminalSession(other, visibleOnly = true))
        recreated.hideTerminalSession(mac)
        assertEquals(token, Store(context).terminalSession(mac))
        assertNull(Store(context).terminalSession(mac, visibleOnly = true))

        assertTrue(recreated.saveTerminalSession(mac, token, visible = true))
        recreated.save(mac, newPairing = true)
        assertNull(Store(context).terminalSession(mac))
    }

    @Test fun keyCapsTakeTheC16Roles() {
        assertEquals(KeyCapLook(DesignTokens.Bg.CONTROL, DesignTokens.Text.PRIMARY, null),
            KeyCapLook.of(KeyLatch.OFF, pressed = false))
        assertEquals(DesignTokens.Bg.CONTROL_OPEN, KeyCapLook.of(KeyLatch.OFF, pressed = true).fill)
        assertEquals(KeyCapLook(DesignTokens.Bg.BRAND_SUBTLE, DesignTokens.Text.BRAND, null),
            KeyCapLook.of(KeyLatch.LATCHED, pressed = false))
        assertEquals(KeyCapLook(DesignTokens.Bg.BRAND_SUBTLE, DesignTokens.Text.BRAND, DesignTokens.Fg.BRAND),
            KeyCapLook.of(KeyLatch.LOCKED, pressed = false))
        for (latch in KeyLatch.values()) {
            assertEquals(DesignTokens.Bg.CONTROL_OPEN, KeyCapLook.of(latch, pressed = true).fill)
        }
    }

    @Test fun tabletopTerminalMatchesDuoAndKeepsTranscriptAndGrid() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = controller.get().apply { setTheme(android.R.style.Theme_Material_NoActionBar) }
        val stream = StreamView(activity, send = {}, onWindows = {}, onDisconnect = {}, onMenus = {}, onPaste = {})
        val root = FrameLayout(activity)
        activity.setContentView(root)
        root.addView(stream, FrameLayout.LayoutParams(960, 660))
        layout(stream)
        val origin = IntArray(2)
        stream.getLocationInWindow(origin)
        val crease = Rect(0, 260, 960, 300)
        val fold = tabletop(Rect(crease).apply { offset(origin[0], origin[1]) })
        val writes = LinkedBlockingQueue<ByteArray>()
        lateinit var pane: MacTerminalPane
        // Wire only the in-memory output and synthetic advertisement. The Session never dials.
        val session = Session(Target("127.0.0.1", 1, ByteArray(32)), DeviceIdentity.generate(),
            "Synthetic viewer", "0.6.2", "0", object : SessionListener {
                override fun onMacTerminal(event: MacTerminal.Event) { pane.receive(event) }
            }, macTerminalSupported = true)
        Session::class.java.getDeclaredField("windowList").apply { isAccessible = true }.set(session,
            WindowList("Synthetic Mac", emptyList(), Source.Desktop, null, null, null, null, null,
                macTerminal = MacTerminal.GENERATION, macTerminalResume = MacTerminal.RESUME_GENERATION))
        Session::class.java.getDeclaredField("out").apply { isAccessible = true }.set(session, object : OutputStream() {
            override fun write(byte: Int) = error("expected framed write")
            override fun write(bytes: ByteArray, offset: Int, length: Int) {
                writes.add(bytes.copyOfRange(offset, offset + length))
            }
        })
        val receive = Session::class.java.getDeclaredMethod("receiveMacTerminal", ByteArray::class.java)
            .apply { isAccessible = true }
        fun nextCommand(op: Int): ByteArray {
            val frame = requireNotNull(writes.poll(3, TimeUnit.SECONDS)) { "missing Terminal command $op" }
            val message = requireNotNull(MessageReader(frame.inputStream()).next())
            assertEquals(Kind.MAC_TERMINAL, message.kind)
            assertEquals(op, message.payload[0].toInt())
            return message.payload
        }
        fun expectedGrid(command: ByteArray): MacTerminal.Size = ByteBuffer.wrap(command, TERMINAL_HEADER_BYTES, 4).let {
            MacTerminal.Size(it.short.toInt(), it.short.toInt())
        }
        val main = shadowOf(Looper.getMainLooper())
        var finishes = 0
        pane = MacTerminalPane(activity, session, null, {}, onFinished = { _, _ -> finishes += 1 })
        try {
            stream.setMacTerminalPane(pane)
            layout(stream)
            main.idle()
            val opening = nextCommand(1)
            val id = opening.copyOfRange(1, TERMINAL_HEADER_BYTES)
            receive.invoke(session, byteArrayOf(2) + id)
            main.idle()
            receive.invoke(session, byteArrayOf(4) + id + "synthetic-fold-transcript\r\n".toByteArray())
            main.idleFor(20, TimeUnit.MILLISECONDS)
            val display = viewTree(pane).single { it.contentDescription == "Terminal" }
            val engineField = display.javaClass.getDeclaredField("engine").apply { isAccessible = true }
            val engine = engineField.get(display) as TerminalEmulator
            val header = viewTree(pane).single { it.contentDescription == "Toggle Terminal keyboard" }
            val key = viewTree(pane).filterIsInstance<HorizontalScrollView>().single()
            assertTrue("key row overflow fades at its edges", key.isHorizontalFadingEdgeEnabled)
            assertFalse(key.isHorizontalScrollBarEnabled)
            val ctrl = viewTree(pane).filterIsInstance<TextView>().single { it.contentDescription == "Control" }
            assertEquals(DesignTokens.Text.PRIMARY, ctrl.currentTextColor)
            ctrl.performClick()
            assertEquals("a latched Ctrl takes text.brand", DesignTokens.Text.BRAND, ctrl.currentTextColor)
            ctrl.performClick()
            assertEquals(DesignTokens.Text.PRIMARY, ctrl.currentTextColor)
            assertTrue(display.hasFocus())

            stream.onWindowFeature(fold)
            layout(stream)
            main.idle()
            for ((name, view) in listOf("header" to header, "transcript" to display, "key row" to key)) {
                val region = bounds(stream, view)
                assertTrue("Terminal $name $region must be above tabletop crease $crease even when the lower pane is larger",
                    region.height() > 0 && region.bottom <= crease.top)
            }
            val flatGrid = expectedGrid(opening)
            val grid = expectedGrid(nextCommand(5))
            assertEquals(flatGrid.columns, grid.columns)
            assertTrue("top pane grid $grid must reduce rows from the flat grid", grid.rows < flatGrid.rows)
            assertEquals(grid.rows, engine.mRows)
            assertSame(engine, engineField.get(display))
            assertTrue(display.hasFocus())
            val transcript = engine.screen.getSelectedText(0, -engine.screen.activeTranscriptRows,
                engine.mColumns, engine.mRows, true, true)
            assertTrue(transcript.contains("synthetic-fold-transcript"))
            val imeHeight = stream.streamWindowHeight - (crease.bottom + 40)
            assertTrue(imeHeight > 0)
            stream.dispatchApplyWindowInsets(WindowInsets.Builder()
                .setInsets(WindowInsets.Type.ime(), Insets.of(0, 0, 0, imeHeight))
                .setVisible(WindowInsets.Type.ime(), true).build())
            layout(stream)
            main.idle()
            assertTrue(bounds(stream, display).bottom <= crease.top)
            assertSame(engine, engineField.get(display))
            assertEquals("keyboard below hinge leaves the same emulator grid", grid.rows, engine.mRows)
            assertNull("keyboard below the hinge should not resize the upper terminal", writes.poll(100, TimeUnit.MILLISECONDS))

            stream.dispatchApplyWindowInsets(WindowInsets.Builder().build())
            stream.onWindowFeature(null)
            layout(stream)
            main.idle()
            assertEquals(flatGrid, expectedGrid(nextCommand(5)))
            assertSame(engine, engineField.get(display))
            assertTrue(display.hasFocus())
            assertEquals(0, finishes)
        } finally {
            pane.retire()
            session.close()
            controller.pause().stop().destroy()
        }
    }

    private fun layout(view: View) {
        view.forceLayout()
        view.measure(
            View.MeasureSpec.makeMeasureSpec(960, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(660, View.MeasureSpec.EXACTLY),
        )
        view.layout(0, 0, 960, 660)
    }

    private fun viewTree(view: View): Sequence<View> = sequence {
        yield(view)
        if (view is ViewGroup) {
            for (index in 0 until view.childCount) yieldAll(viewTree(view.getChildAt(index)))
        }
    }

    private fun bounds(root: ViewGroup, child: View) =
        Rect(0, 0, child.width, child.height).also { root.offsetDescendantRectToMyCoords(child, it) }

    private fun tabletop(crease: Rect) = object : FoldingFeature {
        override val bounds = crease
        override val isSeparating = true
        override val occlusionType = FoldingFeature.OcclusionType.FULL
        override val orientation = FoldingFeature.Orientation.HORIZONTAL
        override val state = FoldingFeature.State.HALF_OPENED
    }

    private companion object {
        const val TERMINAL_HEADER_BYTES = 37
    }
}
