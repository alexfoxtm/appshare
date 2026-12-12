package expo.modules.appsharenetwork

import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** One deadline source for an attempt; a test can fire it by hand. */
fun interface DeadlineScheduler {
  fun schedule(delayMs: Long, task: () -> Unit): AutoCloseable

  companion object {
    private val timer = Executors.newSingleThreadScheduledExecutor { runnable ->
      Thread(runnable, "appshare-pairing-timer").apply { isDaemon = true }
    }

    val default = DeadlineScheduler { delayMs, task ->
      val future = timer.schedule(task, delayMs, TimeUnit.MILLISECONDS)
      AutoCloseable { future.cancel(false) }
    }
  }
}
