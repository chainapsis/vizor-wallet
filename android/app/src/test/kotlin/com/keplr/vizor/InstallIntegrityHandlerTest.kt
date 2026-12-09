package com.keplr.vizor

import android.content.pm.PackageInstaller
import org.junit.Assert.assertEquals
import org.junit.Test

class InstallIntegrityHandlerTest {
    @Test fun fingerprintUsesPlayConsoleFormat() {
        // SHA-256("abc")
        assertEquals(
            "BA:78:16:BF:8F:01:CF:EA:41:41:40:DE:5D:AE:22:23:" +
                "B0:03:61:A3:96:17:7A:9C:B4:10:FF:61:F2:00:15:AD",
            InstallIntegrityHandler.certificateFingerprint("abc".toByteArray()),
        )
    }

    @Test fun packageSourcesHaveStableNames() {
        assertEquals("store", InstallIntegrityHandler.packageSourceName(PackageInstaller.PACKAGE_SOURCE_STORE))
        assertEquals("local_file", InstallIntegrityHandler.packageSourceName(PackageInstaller.PACKAGE_SOURCE_LOCAL_FILE))
        assertEquals("unspecified", InstallIntegrityHandler.packageSourceName(PackageInstaller.PACKAGE_SOURCE_UNSPECIFIED))
    }
}
