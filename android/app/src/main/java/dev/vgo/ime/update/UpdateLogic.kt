package dev.vgo.ime.update

import android.content.pm.PackageInstaller
import org.json.JSONObject

data class ReleaseAsset(
    val name: String,
    val url: String,
    val size: Long,
    /** Lower-case hex SHA-256 from GitHub's `digest`, or null when GitHub did not give one. */
    val sha256: String?,
)

data class ReleaseInfo(
    val tag: String,
    /** Tag without the leading "v", e.g. "0.2.0". */
    val version: String,
    val notes: String,
    /** The `vgo-<tag>.apk` asset, or null when the release has none. */
    val apk: ReleaseAsset?,
)

/** Pure update logic (no network, no Android services) so it runs in JVM unit tests. */
object UpdateLogic {
    const val LATEST_RELEASE_URL = "https://api.github.com/repos/oh-my-oops/vgo/releases/latest"
    const val AUTO_CHECK_INTERVAL_MS = 24L * 60 * 60 * 1000

    /** "v1.2.3" / "1.2" / "1.2.3-rc1" -> [1, 2, 3]; null when the first part is not a number. */
    fun parseVersion(raw: String): List<Int>? {
        val core = raw.trim().removePrefix("v").removePrefix("V").substringBefore('-').substringBefore('+')
        if (core.isEmpty()) return null
        val parts = core.split('.').map { part -> part.takeWhile { it.isDigit() }.toIntOrNull() }
        if (parts.first() == null) return null
        return parts.map { it ?: 0 }
    }

    /** Numeric compare part by part; missing parts count as 0. Null when either side is unparseable. */
    fun compareVersions(a: String, b: String): Int? {
        val x = parseVersion(a) ?: return null
        val y = parseVersion(b) ?: return null
        for (i in 0 until maxOf(x.size, y.size)) {
            val c = x.getOrElse(i) { 0 }.compareTo(y.getOrElse(i) { 0 })
            if (c != 0) return c
        }
        return 0
    }

    fun isNewer(candidate: String, current: String): Boolean = (compareVersions(candidate, current) ?: 0) > 0

    /** "sha256:<64 hex>" -> lower-case hex; anything else (absent, null, other algorithm) -> null. */
    fun parseSha256Digest(digest: String?): String? {
        val hex = digest?.trim()?.takeIf { it.startsWith("sha256:", ignoreCase = true) }
            ?.substring("sha256:".length)?.lowercase() ?: return null
        return hex.takeIf { it.length == 64 && it.all { c -> c in '0'..'9' || c in 'a'..'f' } }
    }

    /** Parses the GitHub "latest release" JSON. Null when it has no tag. */
    fun parseRelease(json: String): ReleaseInfo? {
        val root = JSONObject(json)
        val tag = root.stringOrNull("tag_name")?.trim().orEmpty()
        if (tag.isEmpty()) return null
        val assets = mutableListOf<ReleaseAsset>()
        val arr = root.optJSONArray("assets")
        if (arr != null) {
            for (i in 0 until arr.length()) {
                val a = arr.optJSONObject(i) ?: continue
                assets += ReleaseAsset(
                    name = a.stringOrNull("name").orEmpty(),
                    url = a.stringOrNull("browser_download_url").orEmpty(),
                    size = a.optLong("size", 0L),
                    sha256 = parseSha256Digest(a.stringOrNull("digest")),
                )
            }
        }
        return ReleaseInfo(
            tag = tag,
            version = tag.removePrefix("v").removePrefix("V"),
            notes = root.stringOrNull("body").orEmpty(),
            apk = selectApk(assets, tag),
        )
    }

    /** Only the exact `vgo-<tag>.apk` served over https (what scripts/release.sh uploads). */
    fun selectApk(assets: List<ReleaseAsset>, tag: String): ReleaseAsset? =
        assets.firstOrNull { it.name == "vgo-$tag.apk" && it.url.startsWith("https://") }

    fun notesSnippet(notes: String, maxChars: Int = 400): String {
        val text = notes.replace("\r\n", "\n").trim()
        return if (text.length <= maxChars) text else text.take(maxChars).trimEnd() + "…"
    }

    fun shouldAutoCheck(nowMs: Long, lastCheckMs: Long): Boolean =
        lastCheckMs <= 0L || nowMs < lastCheckMs || nowMs - lastCheckMs >= AUTO_CHECK_INTERVAL_MS

    /** Vietnamese message for a PackageInstaller result; null on success. */
    fun installFailureMessage(status: Int, systemMessage: String?): String? {
        val sys = systemMessage.orEmpty()
        val signatureMismatch = sys.contains("signature", ignoreCase = true) ||
            sys.contains("UPDATE_INCOMPATIBLE", ignoreCase = true)
        return when {
            status == PackageInstaller.STATUS_SUCCESS -> null
            status == PackageInstaller.STATUS_FAILURE_CONFLICT || signatureMismatch ->
                "Android từ chối cập nhật: bản mới ký bằng khóa khác bản đang cài. " +
                    "Muốn dùng bản mới phải gỡ vgo rồi cài lại (nhớ Xuất ZIP dữ liệu tự học trước)."
            status == PackageInstaller.STATUS_FAILURE_INCOMPATIBLE ->
                "Bản này không cài được trên máy này (khác khóa ký, khác CPU hoặc Android quá cũ)."
            status == PackageInstaller.STATUS_FAILURE_ABORTED -> "Đã hủy cài đặt."
            status == PackageInstaller.STATUS_FAILURE_STORAGE -> "Không đủ bộ nhớ để cài."
            status == PackageInstaller.STATUS_FAILURE_BLOCKED -> "Hệ thống chặn cài đặt."
            status == PackageInstaller.STATUS_FAILURE_INVALID -> "File cài đặt hỏng hoặc không hợp lệ."
            else -> "Cài đặt lỗi" + if (sys.isNotBlank()) ": $sys" else "."
        }
    }

    // Android's optString() turns JSON null into the string "null"; treat it as absent.
    private fun JSONObject.stringOrNull(key: String): String? =
        if (!has(key) || isNull(key)) null else optString(key)
}
