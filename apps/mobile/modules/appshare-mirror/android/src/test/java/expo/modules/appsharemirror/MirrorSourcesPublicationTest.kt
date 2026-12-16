package expo.modules.appsharemirror

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test

/**
 * The Sources publication rule: the held catalog is published once and an
 * equal republish is not an event. iOS has always filtered in its `didSet`;
 * Android sent every assignment, so one unchanged window list re-rendered the
 * whole JS stage.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class MirrorSourcesPublicationTest {
  @Before
  fun setUp() {
    Dispatchers.setMain(UnconfinedTestDispatcher())
  }

  @After
  fun tearDown() {
    Dispatchers.resetMain()
  }

  @Test
  fun equalSourcesAreNotRepublished() {
    val session = MirrorSession()
    val seen = mutableListOf<MirrorSession.Sources>()
    session.onSources = { seen += it }

    val first = MirrorSession.Sources(screenOffered = true, displayId = "d1", canControl = true)
    session.sources = first
    // A new object with the same content is the Mac's repeated window list.
    session.sources = first.copy()
    assertEquals(1, seen.size)

    // A real field move is still a change, and the held value is the new one.
    session.sources = first.copy(canControl = false)
    assertEquals(2, seen.size)
    assertEquals(false, session.sources.canControl)
    assertEquals(false, seen.last().canControl)
  }
}
