package sill.android

import org.junit.Assert.assertEquals
import org.junit.Test

class PermissionGuideTest {
    @Test fun firstRequestAndReturnFromSettingsUseTheLiveGrant() {
        assertEquals(PermissionAction.REQUEST, permissionAction(false, false, false))
        assertEquals(PermissionAction.ALLOWED, permissionAction(true, true, false))
        assertEquals(null, permissionAction(true, true, false).button)
        assertEquals(listOf(ViewerPermission.CAMERA, ViewerPermission.MICROPHONE), ViewerPermission.entries.toList())
    }

    @Test fun aDeniedPermissionUsesSettingsOnlyWhenThePromptIsUnavailable() {
        assertEquals(PermissionAction.REQUEST, permissionAction(false, true, true))
        assertEquals(PermissionAction.SETTINGS, permissionAction(false, true, false))
        assertEquals("Open Settings", permissionAction(false, true, false).button)
    }
}
