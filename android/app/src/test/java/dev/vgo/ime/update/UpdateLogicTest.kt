package dev.vgo.ime.update

import android.content.pm.PackageInstaller
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class UpdateLogicTest {
    private val hex = "a".repeat(32) + "0123456789abcdef0123456789ABCDEF"

    private fun releaseJson(tag: String, digest: String? = "\"sha256:$hex\"", assetName: String = "vgo-$tag.apk") = """
        {
          "tag_name": "$tag",
          "body": "- Sửa lỗi gõ\r\n- Thêm cập nhật",
          "assets": [
            {"name": "vgo-$tag.tar.gz", "browser_download_url": "https://github.com/x/src.tar.gz", "size": 10, "digest": null},
            {"name": "$assetName", "browser_download_url": "https://github.com/x/$assetName",
             "size": 12345${if (digest != null) ", \"digest\": $digest" else ""}}
          ]
        }
    """.trimIndent()

    @Test
    fun versionCompareIsNumericPerPart() {
        assertTrue(UpdateLogic.isNewer("v0.1.10", "0.1.9"))
        assertTrue(UpdateLogic.isNewer("v1.0", "0.9.9"))
        assertTrue(UpdateLogic.isNewer("0.2", "0.1.9"))
        assertFalse(UpdateLogic.isNewer("v0.1.9", "0.1.9"))
        assertFalse(UpdateLogic.isNewer("v0.1.8", "0.1.9"))
    }

    @Test
    fun missingPartsCountAsZero() {
        assertEquals(0, UpdateLogic.compareVersions("v1.0", "1.0.0"))
        assertEquals(0, UpdateLogic.compareVersions("1", "1.0.0"))
        assertFalse(UpdateLogic.isNewer("v1.0", "1.0.0"))
        assertTrue(UpdateLogic.isNewer("1.0.0.1", "1.0"))
    }

    @Test
    fun suffixesAreIgnoredAndGarbageIsNeverNewer() {
        assertEquals(listOf(0, 2, 0), UpdateLogic.parseVersion("v0.2.0-rc1"))
        assertEquals(listOf(1, 2, 3), UpdateLogic.parseVersion("1.2.3+build7"))
        assertNull(UpdateLogic.parseVersion("latest"))
        assertNull(UpdateLogic.parseVersion(""))
        assertFalse(UpdateLogic.isNewer("nightly", "0.1.9"))
    }

    @Test
    fun parsesLatestReleaseAndPicksTheApk() {
        val r = UpdateLogic.parseRelease(releaseJson("v0.2.0"))
        assertNotNull(r)
        r!!
        assertEquals("v0.2.0", r.tag)
        assertEquals("0.2.0", r.version)
        assertTrue(r.notes.startsWith("- Sửa lỗi gõ"))
        val apk = r.apk!!
        assertEquals("vgo-v0.2.0.apk", apk.name)
        assertEquals("https://github.com/x/vgo-v0.2.0.apk", apk.url)
        assertEquals(12345L, apk.size)
        assertEquals(hex.lowercase(), apk.sha256)
    }

    @Test
    fun missingOrNullDigestMeansNoHash() {
        assertNull(UpdateLogic.parseRelease(releaseJson("v0.2.0", digest = null))!!.apk!!.sha256)
        assertNull(UpdateLogic.parseRelease(releaseJson("v0.2.0", digest = "null"))!!.apk!!.sha256)
    }

    @Test
    fun releaseWithoutMatchingApkHasNoApk() {
        val r = UpdateLogic.parseRelease(releaseJson("v0.2.0", assetName = "other.apk"))!!
        assertNull(r.apk)
    }

    @Test
    fun nonHttpsAssetIsRejected() {
        val asset = ReleaseAsset("vgo-v1.0.0.apk", "http://example.com/vgo-v1.0.0.apk", 1, null)
        assertNull(UpdateLogic.selectApk(listOf(asset), "v1.0.0"))
    }

    @Test
    fun noTagMeansNoRelease() {
        assertNull(UpdateLogic.parseRelease("{}"))
        assertNull(UpdateLogic.parseRelease("""{"tag_name": null, "assets": []}"""))
    }

    @Test
    fun digestParsing() {
        assertEquals(hex.lowercase(), UpdateLogic.parseSha256Digest("sha256:$hex"))
        assertNull(UpdateLogic.parseSha256Digest(null))
        assertNull(UpdateLogic.parseSha256Digest("sha512:$hex"))
        assertNull(UpdateLogic.parseSha256Digest("sha256:abc"))
        assertNull(UpdateLogic.parseSha256Digest("sha256:" + "z".repeat(64)))
    }

    @Test
    fun notesSnippetTrimsLongText() {
        assertEquals("a\nb", UpdateLogic.notesSnippet("  a\r\nb  "))
        val long = UpdateLogic.notesSnippet("x".repeat(1000), maxChars = 10)
        assertEquals("x".repeat(10) + "…", long)
    }

    @Test
    fun autoCheckAtMostOncePerDay() {
        val day = UpdateLogic.AUTO_CHECK_INTERVAL_MS
        assertTrue(UpdateLogic.shouldAutoCheck(nowMs = 1_000L, lastCheckMs = 0L))
        assertFalse(UpdateLogic.shouldAutoCheck(nowMs = 10 * day, lastCheckMs = 10 * day - 1))
        assertTrue(UpdateLogic.shouldAutoCheck(nowMs = 10 * day, lastCheckMs = 9 * day))
        // Clock moved backwards: check again rather than wait forever.
        assertTrue(UpdateLogic.shouldAutoCheck(nowMs = 5 * day, lastCheckMs = 9 * day))
    }

    @Test
    fun installStatusMessages() {
        assertNull(UpdateLogic.installFailureMessage(PackageInstaller.STATUS_SUCCESS, null))
        val conflict = UpdateLogic.installFailureMessage(PackageInstaller.STATUS_FAILURE_CONFLICT, null)!!
        assertTrue(conflict.contains("khóa khác"))
        val bySystemText = UpdateLogic.installFailureMessage(
            PackageInstaller.STATUS_FAILURE,
            "INSTALL_FAILED_UPDATE_INCOMPATIBLE: signatures do not match",
        )
        assertEquals(conflict, bySystemText)
        assertTrue(
            UpdateLogic.installFailureMessage(PackageInstaller.STATUS_FAILURE_INCOMPATIBLE, null)!!
                .contains("khóa ký")
        )
        assertEquals("Đã hủy cài đặt.", UpdateLogic.installFailureMessage(PackageInstaller.STATUS_FAILURE_ABORTED, null))
        assertEquals("Cài đặt lỗi: boom", UpdateLogic.installFailureMessage(PackageInstaller.STATUS_FAILURE, "boom"))
    }
}
