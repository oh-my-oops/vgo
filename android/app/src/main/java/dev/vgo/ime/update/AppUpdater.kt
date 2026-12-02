package dev.vgo.ime.update

// RULE: this is the ONLY place in vgo that touches the network (INTERNET permission).
// It may only run from the settings screen (SettingsActivity opening, or a button tap there).
// Never call it from VgoInputMethodService / the IME session code path, never from a
// background service, WorkManager, alarm or receiver. A keyboard sees everything the user
// types; keeping network code out of the typing path is the privacy promise.

import android.app.Application
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInstaller
import android.os.Build
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.ContextCompat
import androidx.core.content.IntentCompat
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import dev.vgo.ime.BuildConfig
import dev.vgo.ime.prefs.VgoPreferences
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest

sealed interface UpdateState {
    data object Idle : UpdateState
    data object Checking : UpdateState
    data object UpToDate : UpdateState
    data object NoRelease : UpdateState
    data class Available(val release: ReleaseInfo) : UpdateState
    data class NeedInstallPermission(val release: ReleaseInfo) : UpdateState
    data class Downloading(val release: ReleaseInfo, val done: Long, val total: Long) : UpdateState
    data class Installing(val release: ReleaseInfo) : UpdateState
    /** [release] kept so the user can retry "Tải và cài" after a download/install failure. */
    data class Failed(val message: String, val release: ReleaseInfo? = null) : UpdateState
}

/** Survives rotation, so a download in progress is not lost when the tablet turns. */
class UpdateViewModel(app: Application) : AndroidViewModel(app) {
    val currentVersion: String = BuildConfig.VERSION_NAME

    var state: UpdateState by mutableStateOf(UpdateState.Idle)
        private set

    /** System confirmation screen to show; the activity launches it and calls [consumeConfirmIntent]. */
    var confirmIntent: Intent? by mutableStateOf(null)
        private set

    private val preferences = VgoPreferences(app)
    private var job: Job? = null
    private var autoChecked = false

    private val resultReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
            if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
                confirmIntent = IntentCompat.getParcelableExtra(intent, Intent.EXTRA_INTENT, Intent::class.java)
                if (confirmIntent == null) state = UpdateState.Failed("Không mở được màn hình xác nhận cài đặt.")
                return
            }
            val msg = UpdateLogic.installFailureMessage(
                status, intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE),
            )
            // On success Android restarts the app; this state is only seen if it does not.
            state = if (msg == null) UpdateState.UpToDate else UpdateState.Failed(msg, (state as? UpdateState.Installing)?.release)
        }
    }

    init {
        ContextCompat.registerReceiver(
            app, resultReceiver, IntentFilter(ACTION_INSTALL_RESULT), ContextCompat.RECEIVER_NOT_EXPORTED,
        )
    }

    override fun onCleared() {
        getApplication<Application>().unregisterReceiver(resultReceiver)
    }

    /** Called when the settings screen opens: checks at most once per 24h. */
    fun autoCheck() {
        if (autoChecked) return
        autoChecked = true
        if (UpdateLogic.shouldAutoCheck(System.currentTimeMillis(), preferences.lastUpdateCheckMs())) check()
    }

    fun check() {
        if (job?.isActive == true) return
        state = UpdateState.Checking
        preferences.setLastUpdateCheckMs(System.currentTimeMillis())
        job = viewModelScope.launch {
            state = withContext(Dispatchers.IO) { fetchLatest() }
        }
    }

    fun downloadAndInstall(release: ReleaseInfo) {
        if (job?.isActive == true) return
        val app = getApplication<Application>()
        val asset = release.apk ?: return
        if (!app.packageManager.canRequestPackageInstalls()) {
            state = UpdateState.NeedInstallPermission(release)
            return
        }
        state = UpdateState.Downloading(release, 0L, asset.size)
        job = viewModelScope.launch {
            val file = File(app.cacheDir, "vgo-update.apk")
            try {
                withContext(Dispatchers.IO) {
                    download(asset, file) { done, total -> state = UpdateState.Downloading(release, done, total) }
                }
                state = UpdateState.Installing(release)
                withContext(Dispatchers.IO) { install(app, file) }
            } catch (e: UpdateException) {
                state = UpdateState.Failed(e.message.orEmpty(), release)
            } catch (e: IOException) {
                state = UpdateState.Failed("Lỗi mạng khi tải bản cập nhật. Thử lại sau.", release)
            } catch (e: Exception) {
                state = UpdateState.Failed("Không cài được: ${e.message ?: e.javaClass.simpleName}", release)
            } finally {
                // The session already holds its own copy once committed; never keep the APK around.
                file.delete()
            }
        }
    }

    fun consumeConfirmIntent() {
        confirmIntent = null
    }

    fun onConfirmLaunchFailed() {
        confirmIntent = null
        state = UpdateState.Failed("Không mở được màn hình xác nhận cài đặt.")
    }

    private fun fetchLatest(): UpdateState {
        val conn = try {
            (URL(UpdateLogic.LATEST_RELEASE_URL).openConnection() as HttpURLConnection).apply {
                connectTimeout = TIMEOUT_MS
                readTimeout = TIMEOUT_MS
                setRequestProperty("Accept", "application/vnd.github+json")
                setRequestProperty("User-Agent", "vgo-android")
            }
        } catch (e: IOException) {
            return UpdateState.Failed(NETWORK_ERROR)
        }
        return try {
            when (val code = conn.responseCode) {
                HttpURLConnection.HTTP_OK -> {
                    val body = conn.inputStream.bufferedReader().use { it.readText() }
                    val release = runCatching { UpdateLogic.parseRelease(body) }
                        .getOrElse { return UpdateState.Failed("Không đọc được trả lời của GitHub.") }
                        ?: return UpdateState.NoRelease
                    if (UpdateLogic.isNewer(release.version, currentVersion)) {
                        UpdateState.Available(release)
                    } else {
                        UpdateState.UpToDate
                    }
                }
                HttpURLConnection.HTTP_NOT_FOUND -> UpdateState.NoRelease
                HttpURLConnection.HTTP_FORBIDDEN, 429 ->
                    UpdateState.Failed("GitHub đang giới hạn số lần hỏi, thử lại sau ít phút.")
                else -> UpdateState.Failed("Máy chủ GitHub trả lỗi (HTTP $code). Thử lại sau.")
            }
        } catch (e: IOException) {
            UpdateState.Failed(NETWORK_ERROR)
        } finally {
            conn.disconnect()
        }
    }

    /** Streams the APK into [file], checking size and SHA-256 (when GitHub gave one). */
    private fun download(asset: ReleaseAsset, file: File, onProgress: (Long, Long) -> Unit) {
        val conn = (URL(asset.url).openConnection() as HttpURLConnection).apply {
            connectTimeout = TIMEOUT_MS
            readTimeout = TIMEOUT_MS
            instanceFollowRedirects = true // GitHub redirects to its https CDN
            setRequestProperty("User-Agent", "vgo-android")
        }
        try {
            if (conn.responseCode != HttpURLConnection.HTTP_OK) {
                throw UpdateException("Không tải được file cài đặt (HTTP ${conn.responseCode}).")
            }
            if (conn.url.protocol != "https") throw UpdateException("Bị chuyển hướng sang kết nối không an toàn, đã dừng.")
            val total = if (asset.size > 0) asset.size else conn.contentLengthLong
            val sha = MessageDigest.getInstance("SHA-256")
            var done = 0L
            var lastReport = 0L
            conn.inputStream.use { input ->
                file.outputStream().use { out ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        done += n
                        if (asset.size > 0 && done > asset.size) throw UpdateException(SIZE_MISMATCH)
                        sha.update(buf, 0, n)
                        out.write(buf, 0, n)
                        if (done - lastReport >= 256 * 1024) {
                            lastReport = done
                            onProgress(done, total)
                        }
                    }
                }
            }
            onProgress(done, total)
            if (asset.size > 0 && done != asset.size) throw UpdateException(SIZE_MISMATCH)
            val expected = asset.sha256
            if (expected != null) {
                val actual = sha.digest().joinToString("") { "%02x".format(it) }
                if (actual != expected) throw UpdateException("File tải về không khớp mã kiểm tra SHA-256, đã hủy cài đặt.")
            }
        } finally {
            conn.disconnect()
        }
    }

    /** Hands the APK to PackageInstaller; the result arrives in [resultReceiver]. */
    private fun install(context: Context, file: File) {
        val installer = context.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
            setAppPackageName(context.packageName)
            setSize(file.length())
        }
        val sessionId = installer.createSession(params)
        installer.openSession(sessionId).use { session ->
            try {
                file.inputStream().use { input ->
                    session.openWrite("vgo.apk", 0, file.length()).use { out ->
                        input.copyTo(out)
                        session.fsync(out)
                    }
                }
                val callback = Intent(ACTION_INSTALL_RESULT).setPackage(context.packageName)
                val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                    (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0)
                session.commit(PendingIntent.getBroadcast(context, sessionId, callback, flags).intentSender)
            } catch (e: Exception) {
                session.abandon()
                throw e
            }
        }
    }

    private class UpdateException(message: String) : Exception(message)

    private companion object {
        const val ACTION_INSTALL_RESULT = "dev.vgo.ime.update.INSTALL_RESULT"
        const val TIMEOUT_MS = 20_000
        const val NETWORK_ERROR = "Lỗi mạng: không kết nối được GitHub."
        const val SIZE_MISMATCH = "File tải về sai kích thước, đã hủy cài đặt."
    }
}
