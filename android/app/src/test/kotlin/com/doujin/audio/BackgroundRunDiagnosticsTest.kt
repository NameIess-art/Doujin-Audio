package com.doujin.audio

import com.doujin.audio.channel.*

import android.app.ApplicationExitInfo
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class BackgroundRunDiagnosticsTest {
    @Test
    fun `detects vivo cleaner force stops`() {
        assertTrue(
            isCleanerForceStop(
                reason = ApplicationExitInfo.REASON_USER_REQUESTED,
                description = "stop com.doujin.audio due to single-cleaner"
            )
        )
    }

    @Test
    fun `does not report unrelated exits as cleaner force stops`() {
        assertFalse(
            isCleanerForceStop(
                reason = ApplicationExitInfo.REASON_LOW_MEMORY,
                description = "low memory"
            )
        )
        assertFalse(
            isCleanerForceStop(
                reason = ApplicationExitInfo.REASON_USER_REQUESTED,
                description = "removed from recents"
            )
        )
    }

    @Test
    fun `vivo settings prefer high background usage before auto start`() {
        assertEquals(
            listOf(
                "com.iqoo.powersaving.battery.high.power.jump" to "com.iqoo.powersaving",
                "com.iqoo.secure.BGSTARTUPMANAGER" to "com.vivo.permissionmanager"
            ),
            vivoBackgroundSettingsTargets("vivo")
        )
        assertTrue(vivoBackgroundSettingsTargets("VIVO").isNotEmpty())
        assertTrue(vivoBackgroundSettingsTargets("google").isEmpty())
    }

    @Test
    fun `vendor settings resolve targets for major OEMs`() {
        assertTrue(vendorBackgroundSettingsTargets("Xiaomi").isNotEmpty())
        assertTrue(vendorBackgroundSettingsTargets("Redmi").isNotEmpty())
        assertTrue(vendorBackgroundSettingsTargets("HUAWEI").isNotEmpty())
        assertTrue(vendorBackgroundSettingsTargets("HONOR").isNotEmpty())
        assertTrue(vendorBackgroundSettingsTargets("OPPO").isNotEmpty())
        assertTrue(vendorBackgroundSettingsTargets("OnePlus").isNotEmpty())
        assertTrue(vendorBackgroundSettingsTargets("realme").isNotEmpty())
        assertTrue(vendorBackgroundSettingsTargets("samsung").isNotEmpty())
        assertTrue(vendorBackgroundSettingsTargets("iQOO").isNotEmpty())
        assertTrue(vendorBackgroundSettingsTargets("Google").isEmpty())
    }
}
