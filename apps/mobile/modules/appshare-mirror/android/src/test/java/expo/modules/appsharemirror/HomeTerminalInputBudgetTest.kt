package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * The outbound input channel is bounded by entries; this budget is the
 * aggregate byte bound. Admission reserves, consumption releases, and owner
 * retirement discards the accounting.
 */
class HomeTerminalInputBudgetTest {
  @Test
  fun refusesBeyondTheAggregateBudgetAndAdmitsAgainAfterRelease() {
    val budget = HomeTerminalInputBudget(limit = 64)
    assertTrue(budget.tryReserve(40))
    assertTrue(budget.tryReserve(24))
    assertEquals(64, budget.bytes)

    // The whole amount must fit: nothing is reserved by a refused admission.
    assertFalse(budget.tryReserve(1))
    assertEquals(64, budget.bytes)

    // Consuming one queued entry releases exactly its bytes.
    budget.release(40)
    assertEquals(24, budget.bytes)
    assertTrue(budget.tryReserve(40))
    assertEquals(64, budget.bytes)

    budget.release(24)
    budget.release(40)
    assertEquals(0, budget.bytes)
    assertTrue(budget.tryReserve(64))
  }

  @Test
  fun retirementDiscardsAccountingAndRefusesLaterAdmission() {
    val budget = HomeTerminalInputBudget(limit = 64)
    assertTrue(budget.tryReserve(64))
    budget.retire()
    assertEquals(0, budget.bytes)
    assertFalse(budget.tryReserve(1))

    // A writer that resumes after retirement must not drive the count negative.
    budget.release(64)
    assertEquals(0, budget.bytes)
    assertFalse(budget.tryReserve(1))
  }

  @Test
  fun releasingMoreThanWasReservedIsARefusedBug() {
    val budget = HomeTerminalInputBudget(limit = 64)
    assertTrue(budget.tryReserve(8))
    try {
      budget.release(9)
      fail("expected the over-release to be rejected")
    } catch (_: IllegalStateException) {
      // The accounting stays exact instead of going negative.
    }
    assertEquals(8, budget.bytes)
  }
}
