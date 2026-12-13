package sill.protocol

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertTrue

class QuitSharedAppTest {
    private val session = Any()
    private val scope = "c3333333-3333-4333-8333-333333333333"
    private val otherScope = "d4444444-4444-4444-8444-444444444444"

    @Test fun directWindowFetchUsesFreshRowsBeforeAControlPress() {
        val model = MacMenuModel()
        model.subscribe()
        val top = assertIs<MenuUpdate.Top>(model.receive(topLevel()))
        val heading = top.rows.first { it.title == QuitSharedApp.WINDOW_MENU }
        val fetch = model.open(heading, quitSharedApp = true)!!
        val answer = Json.bytes(mapOf(
            "version" to 4, "answering" to fetch["token"], "menu" to heading.id,
            "items" to listOf(
                mapOf("id" to "1000.1", "title" to "Close Shared Window"),
                mapOf("id" to "1000.2", "title" to "Quit Shared App…", "action" to "quitSharedApp"),
            ),
        ))
        val items = assertIs<MenuUpdate.Items>(model.receive(answer))
        val close = items.rows.first { it.title == "Close Shared Window" }
        assertIs<MenuPress.Send>(model.choose(close))
        assertTrue(QuitSharedApp.isQuit(items.rows.last()))
    }

    @Test fun cancellingAnOldDirectFetchPreservesANewerMenuAndDropsLateAnswers() {
        val model = MacMenuModel()
        model.subscribe()
        val top = assertIs<MenuUpdate.Top>(model.receive(topLevel()))
        val heading = top.rows.first { it.title == QuitSharedApp.WINDOW_MENU }
        val old = model.open(heading)!!
        val newer = model.open(heading, quitSharedApp = true)!!
        model.cancelOpen(old["token"] as Int)
        fun answer(token: Any?) = Json.bytes(mapOf(
            "version" to 4, "answering" to token, "menu" to heading.id,
            "items" to listOf(mapOf("id" to "1000.1", "title" to "Close Shared Window")),
        ))
        assertIs<MenuUpdate.Ignored>(model.receive(answer(old["token"])))
        assertIs<MenuUpdate.Items>(model.receive(answer(newer["token"])))
        val cancelled = model.open(heading)!!
        model.cancelOpen(cancelled["token"] as Int)
        assertIs<MenuUpdate.Ignored>(model.receive(answer(cancelled["token"])))
    }

    @Test fun freshSharedWindowFetchOptsInOnlyWhileControlIsLive() {
        val model = MacMenuModel()
        assertEquals(mapOf("token" to 1), model.subscribe())
        val top = assertIs<MenuUpdate.Top>(model.receive(topLevel()))
        val window = top.rows.first { it.title == QuitSharedApp.WINDOW_MENU }
        val file = top.rows.first { it.title == "File" }
        val live = live(share())

        val opted = model.open(window, quitSharedApp = QuitSharedApp.optIn(window, live))!!
        assertEquals(true, opted["quitSharedApp"])
        assertEquals(setOf("version", "id", "title", "token", "quitSharedApp"), opted.keys)
        assertEquals(window.title, opted["title"])

        val again = model.open(window, quitSharedApp = QuitSharedApp.optIn(window, live))!!
        assertEquals(true, again["quitSharedApp"])
        assertTrue((again["token"] as Int) > (opted["token"] as Int))

        assertFalse(model.open(file, quitSharedApp = true)!!.containsKey("quitSharedApp"))
        assertFalse(model.open(window)!!.containsKey("quitSharedApp"))
        assertFalse(QuitSharedApp.optIn(window, live.copy(foreground = false)))
        assertFalse(QuitSharedApp.optIn(window, live.copy(paired = false, authorized = false)))
        assertFalse(QuitSharedApp.optIn(window, live.copy(locked = true, authorized = false, scope = null)))
        assertFalse(QuitSharedApp.optIn(window, live.copy(ended = true)))
        assertFalse(QuitSharedApp.optIn(window, live.copy(stale = true)))
        assertFalse(QuitSharedApp.optIn(window, live.copy(authorized = false)))
        assertFalse(QuitSharedApp.optIn(file, live))
        val stale = MacMenuModel()
        stale.subscribe()
        stale.receive("""{"version":4,"app":"Notes","stale":true,"menus":[
            {"id":"1000","title":"Shared Window","submenu":true,"enabled":true}
        ]}""".toByteArray())
        assertNull(stale.open(stale.rows[0], quitSharedApp = true))
    }

    @Test fun kind24QuitActionIsParsedAndPressedAsANormalMenuItem() {
        val model = MacMenuModel()
        model.subscribe()
        model.receive(topLevel())
        val window = model.rows.first { it.title == QuitSharedApp.WINDOW_MENU }
        val fetch = model.open(window, quitSharedApp = true)!!
        val opened = assertIs<MenuUpdate.Items>(model.receive("""{"version":4,"answering":${fetch["token"]},"menu":"1000","items":[
            {"id":"1000.1","title":"Close Shared Window","enabled":true},
            {"id":"1000.2","title":"${QuitSharedApp.ITEM_TITLE}","enabled":true,"action":"quitSharedApp"},
            {"id":"1000.3","title":"Weird","enabled":true,"action":"forceQuit"},
            {"id":"1000.4","title":"Plain","enabled":true}
        ]}""".toByteArray()))
        val close = opened.rows[0]
        val quit = opened.rows[1]
        assertNull(close.action)
        assertNull(close.quitEpoch)
        assertEquals(QuitSharedApp.ACTION, quit.action)
        assertEquals(1L, quit.quitEpoch)
        assertEquals(QuitSharedApp.ITEM_TITLE, quit.title)
        assertNull(opened.rows[2].action)
        assertNull(opened.rows[3].action)
        assertTrue(QuitSharedApp.isQuit(quit))
        assertFalse(QuitSharedApp.isQuit(close))

        val press = assertIs<MenuPress.Send>(model.choose(quit))
        assertEquals(setOf("version", "id", "title", "token"), press.body.keys)
        assertEquals("1000.2", press.body["id"])
        assertEquals(QuitSharedApp.ITEM_TITLE, press.body["title"])
        assertEquals(4, press.body["version"])
        assertFalse(press.body.containsKey("action"))
        assertFalse(press.body.containsKey("quitSharedApp"))
    }

    @Test fun confirmationStaysOnTheCapturedShareUntilItIsSent() {
        val list = share()
        val live = live(list)
        val quit = quitRow()
        val captured = QuitSharedApp.capture(quit, live)!!
        assertEquals(session, captured.session)
        assertEquals(scope, captured.scope)
        assertEquals(8L, captured.windowId)
        assertEquals("com.apple.Notes", captured.app)
        assertEquals("Notes", captured.menuApp)
        assertEquals(quit.id, captured.row.id)
        assertEquals(4, captured.row.version)
        assertTrue(QuitSharedApp.stillCurrent(captured, live, quit))
        assertTrue(QuitSharedApp.wireStill(captured, list, paired = true))
        val stillShared = list.copy(scopedWindowSwitchFailed = true)
        assertTrue(QuitSharedApp.authorized(stillShared, paired = true))
        assertTrue(QuitSharedApp.wireStill(captured, stillShared, paired = true))
        val message = QuitSharedApp.confirmMessage(captured.menuApp)
        assertTrue(message.contains("closes all windows of Notes"))
        assertTrue(message.contains("macOS may ask to save"))
        assertTrue(QuitSharedApp.confirmMessage(null).contains("closes all windows of the shared app"))

        assertNull(QuitSharedApp.capture(quit.copy(action = null), live))
        assertNull(QuitSharedApp.capture(quit, live.copy(foreground = false)))
        assertFalse(QuitSharedApp.stillCurrent(captured, live.copy(session = Any()), quit))
        assertFalse(QuitSharedApp.stillCurrent(captured, live.copy(foreground = false), quit))
        assertFalse(QuitSharedApp.stillCurrent(captured, live.copy(locked = true), quit))
        assertFalse(QuitSharedApp.stillCurrent(captured, live.copy(authorized = false), quit))
        assertFalse(QuitSharedApp.stillCurrent(captured, live.copy(scope = otherScope), quit))
        assertFalse(QuitSharedApp.stillCurrent(captured, live.copy(windowId = 9L), quit))
        assertFalse(QuitSharedApp.stillCurrent(captured, live.copy(app = "com.other.App"), quit))
        assertFalse(QuitSharedApp.stillCurrent(captured, live.copy(menuApp = "Other"), quit))
        assertFalse(QuitSharedApp.stillCurrent(captured, live.copy(launchID = "launch-2"), quit))
        assertFalse(QuitSharedApp.stillCurrent(captured, live.copy(menuVersion = 5), quit))
        assertFalse(QuitSharedApp.stillCurrent(captured, live.copy(stale = true), quit))
        assertFalse(QuitSharedApp.stillCurrent(captured, live.copy(ended = true), quit))
        assertFalse(QuitSharedApp.stillCurrent(captured, live, quit.copy(title = "Quit")))
        assertFalse(QuitSharedApp.stillCurrent(captured, live, quit.copy(enabled = false)))
        assertFalse(QuitSharedApp.stillCurrent(captured, live, quit.copy(quitEpoch = 9L)))
        assertNull(QuitSharedApp.capture(quit.copy(quitEpoch = null), live))

        val locked = share(""" ,"locked":true """)
        assertNull(locked.scopedWindowSwitch)
        assertFalse(QuitSharedApp.authorized(locked, paired = true))
        assertFalse(QuitSharedApp.wireStill(captured, locked, paired = true))
        assertFalse(QuitSharedApp.wireStill(captured, share().copy(active = Source.Window(9)), paired = true))
        assertFalse(QuitSharedApp.wireStill(captured, list, paired = false))
        assertFalse(QuitSharedApp.authorized(share().copy(active = Source.Desktop), paired = true))
        assertFalse(QuitSharedApp.authorized(share(), paired = false))
    }

    @Test fun quitRowOnlyFromTheOptedInFetch() {
        val model = MacMenuModel()
        model.subscribe()
        val top = assertIs<MenuUpdate.Top>(model.receive("""{"version":4,"app":"Notes","menus":[
            {"id":"1000","title":"Shared Window","submenu":true,"enabled":true},
            {"id":"1000.2","title":"${QuitSharedApp.ITEM_TITLE}","enabled":true,"action":"quitSharedApp"},
            {"id":"2","title":"File","submenu":true,"enabled":true}
        ]}""".toByteArray()))
        assertEquals(listOf("Shared Window", "File"), top.rows.map { it.title })
        assertTrue(top.rows.all { it.action == null && it.quitEpoch == null })

        val window = top.rows.first { it.title == QuitSharedApp.WINDOW_MENU }
        val ordinary = model.open(window)!!
        val plain = assertIs<MenuUpdate.Items>(model.receive(items(ordinary["token"] as Int)))
        assertEquals(listOf("Close Shared Window", "Weird", "", "Plain"), plain.rows.map { it.title })
        assertTrue(plain.rows.all { it.action == null && it.quitEpoch == null })
        assertTrue(plain.rows.any { it.separator })

        val first = model.open(window, quitSharedApp = true)!!
        val second = model.open(window, quitSharedApp = true)!!
        assertIs<MenuUpdate.Ignored>(model.receive(items(first["token"] as Int)))
        val opened = assertIs<MenuUpdate.Items>(model.receive(items(second["token"] as Int)))
        val close = opened.rows[0]
        val quit = opened.rows[1]
        assertEquals(listOf("Close Shared Window", QuitSharedApp.ITEM_TITLE, "Weird", "", "Plain"), opened.rows.map { it.title })
        assertNull(close.action)
        assertNull(close.quitEpoch)
        assertEquals(QuitSharedApp.ACTION, quit.action)
        assertEquals(2L, quit.quitEpoch)
        assertNull(opened.rows[2].action)
        val captured = QuitSharedApp.capture(quit, live(share()))!!
        assertEquals(2L, captured.row.quitEpoch)
        assertFalse(QuitSharedApp.stillCurrent(captured, live(share()), quit.copy(quitEpoch = 1L)))
        val press = assertIs<MenuPress.Send>(model.choose(quit))
        assertEquals(setOf("version", "id", "title", "token"), press.body.keys)
    }

    private fun items(token: Int) = """{"version":4,"answering":$token,"menu":"1000","items":[
        {"id":"1000.1","title":"Close Shared Window","enabled":true},
        {"id":"1000.2","title":"${QuitSharedApp.ITEM_TITLE}","enabled":true,"action":"quitSharedApp"},
        {"id":"1000.3","title":"Weird","enabled":true,"action":"forceQuit"},
        {"separator":true},
        {"id":"1000.4","title":"Plain","enabled":true}
    ]}""".toByteArray()

    private fun quitRow() = MenuRow(
        "1000.2", QuitSharedApp.ITEM_TITLE, null, true, false, false, null, 4, QuitSharedApp.ACTION, 1L,
    )

    private fun live(list: WindowList, authorized: Boolean = QuitSharedApp.authorized(list, true)) = QuitSharedApp.Live(
        session = session,
        ended = false,
        paired = true,
        foreground = true,
        locked = list.locked == true || list.offConsole == true,
        scope = list.scopedWindowSwitch,
        launchID = list.launchID,
        windowId = (list.active as? Source.Window)?.id,
        app = QuitSharedApp.appKey(list),
        menuApp = "Notes",
        menuVersion = 4,
        stale = false,
        authorized = authorized,
    )

    private fun topLevel() = """{"version":4,"app":"Notes","menus":[
        {"id":"1000","title":"Shared Window","submenu":true,"enabled":true},
        {"id":"2","title":"File","submenu":true,"enabled":true}
    ]}""".toByteArray()

    private fun share(extra: String = "") = WindowList.parse("""{
        "macName":"Mac",
        "windows":[{"id":8,"title":"Note","appName":"Notes","bundleID":"com.apple.Notes","width":1,"height":1}],
        "active":{"window":{"_0":8}},
        "launchID":"launch-1",
        "scopedWindow":true,
        "scopedWindowSwitch":"$scope"$extra
    }""".toByteArray())!!
}
