package sill.protocol

import kotlin.test.Test
import kotlin.test.assertTrue

class SessionAppListTest {
    @Test fun malformedAppListIsDroppedWithoutThrowing() {
        val lists = mutableListOf<List<AppInfo>>()
        val session = Session(Target("127.0.0.1", 1, ByteArray(32)), DeviceIdentity.generate(),
            "Galaxy Fold", "0.1", "1", object : SessionListener {
                override fun onAppList(apps: List<AppInfo>) { lists.add(apps) }
            })
        try {
            val handle = Session::class.java.getDeclaredMethod("handle", Message::class.java).apply { isAccessible = true }
            for (payload in listOf("[\"\\uZZZZ\"]", "[\"\\u+041\"]", "[\"\\u12\"]")) {
                handle.invoke(session, Message(Kind.APP_LIST, 0.0, false, payload.toByteArray()))
            }
            assertTrue(lists.isEmpty())
        } finally {
            session.close()
        }
    }
}
