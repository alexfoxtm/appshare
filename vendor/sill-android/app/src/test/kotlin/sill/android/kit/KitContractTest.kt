package sill.android.kit

import org.junit.Assert.assertEquals
import org.junit.Test
import sill.android.CodeEntry

class KitContractTest {
    @Test
    fun codeEntryGroupsAndNormalizesDigits() {
        assertEquals(listOf(0..2, 3..5), CodeEntry.groups)
        assertEquals("123456", CodeEntry.of("12 3x4567").code)
    }
}
