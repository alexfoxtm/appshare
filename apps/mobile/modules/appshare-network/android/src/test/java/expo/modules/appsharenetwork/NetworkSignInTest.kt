package expo.modules.appsharenetwork

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.ArrayDeque

/** Pure driver tests: no Android, engine, browser or clock. */
class NetworkSignInTest {
  private class ManualHost : SignInHost {
    var time = 0L
    var foreground = true
    var left: (() -> Unit)? = null
    val serial = ArrayDeque<() -> Unit>()
    val timers = mutableListOf<Pair<Long, () -> Unit>>()
    val opened = mutableListOf<String>()

    override fun now() = time
    override fun isForeground() = foreground

    override fun watchForeground(onLeave: () -> Unit): AutoCloseable {
      left = onLeave
      return AutoCloseable { left = null }
    }

    override fun schedule(delayMs: Long, task: () -> Unit): AutoCloseable {
      timers += delayMs to task
      return AutoCloseable {}
    }

    override fun serial(task: () -> Unit) {
      serial += task
    }

    override fun openBrowser(url: String, commit: () -> Boolean, result: (Boolean) -> Unit) {
      if (!commit()) return result(false)
      opened += url
      result(true)
    }

    fun drainSerial() {
      while (serial.isNotEmpty()) serial.removeFirst()()
    }

    fun fire(delayMs: Long) {
      val next = timers.first { it.first == delayMs }
      timers.remove(next)
      next.second()
    }
  }

  private class FakeEngine(
    var status: SignInStatus = SignInStatus("needsLogin", null, false),
  ) : SignInEngine {
    var starts = 0
    var stops = 0
    var logins = 0

    override fun signInStatus() = status
    override fun signInStart(onChecked: () -> Unit): Boolean {
      starts++
      onChecked()
      return true
    }
    override fun loginCurrent(ticket: Long) = ticket == logins.toLong()
    override fun signInStop(): Boolean = (++stops) > 0
    override fun signInLogin(): Long = (++logins).toLong()
  }

  @Test
  fun aUserSignInOpensTheVerifiedLoginUrlOnce() {
    val host = ManualHost()
    val engine = FakeEngine()
    val driver = NetworkSignIn(engine)
    val replies = mutableListOf<Map<String, Any?>>()
    val url = "https://login.tailscale.com/a/abc_123"

    driver.begin("signin-1", Any(), host, { true }) { replies += it }
    host.drainSerial() // start: needsLogin -> one login request
    assertEquals(1, engine.logins)

    driver.onLoginUrl("https://login.tailscale.com/a/stale", 87)
    driver.onLoginUrl(url, 1)
    host.fire(1_000) // observe: the URL is ready -> the one handoff
    assertEquals(listOf(url), host.opened)
    assertEquals(listOf(NetworkSignIn.phase("opened")), replies)
  }

  @Test
  fun aCancelBeforeAdmissionRefusesTheAttempt() {
    val host = ManualHost()
    val engine = FakeEngine()
    val driver = NetworkSignIn(engine)
    val replies = mutableListOf<Map<String, Any?>>()

    driver.cancel("signin-1")
    repeat(80) { driver.cancel("early-$it") }
    driver.begin("signin-1", Any(), host, { true }) { replies += it }

    assertEquals(listOf(NetworkSignIn.phase("cancelled")), replies)
    assertEquals(0, engine.starts)
    assertTrue(host.opened.isEmpty())
    assertNull(host.left)

    engine.status = SignInStatus("stopped", null, false)
    driver.begin("stopped", Any(), host, { true }) { replies += it }
    host.drainSerial()
    assertEquals(NetworkSignIn.failure("start-failed"), replies.last())

    engine.status = SignInStatus("needsLogin", null, false)
    driver.begin("retired", Any(), host, { true }) { replies += it }
    host.drainSerial()
    engine.logins++
    host.fire(1_000)
    assertEquals(NetworkSignIn.failure("login-failed"), replies.last())
    assertTrue(host.opened.isEmpty())
  }
}
