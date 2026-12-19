package com.viewdex.app

import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.StatFs
import android.provider.OpenableColumns
import android.provider.Settings
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val STORAGE_CHANNEL = "com.viewdex.app/storage"
    private val FILE_OPEN_CHANNEL = "com.viewdex.app/file_open"
    private val UPDATER_CHANNEL = "com.viewdex.app/updater"

    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    private var pendingInitialFile: CompletableFuture<Map<String, String?>?>? = null
    private var fileChannel: MethodChannel? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val launchIntent = intent
        if (launchIntent != null &&
            (launchIntent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) == 0
        ) {
            handleIntent(launchIntent, isInitial = true)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIntent(intent, isInitial = false)
    }

    override fun onDestroy() {
        ioExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun handleIntent(intent: Intent, isInitial: Boolean) {
        val action = intent.action
        if (Intent.ACTION_VIEW != action &&
            Intent.ACTION_SEND != action &&
            Intent.ACTION_SEND_MULTIPLE != action
        ) {
            return
        }

        val uri = extractUriFromIntent(intent) ?: return
        val intentMimeType = intent.type

        val future = CompletableFuture<Map<String, String?>?>()
        if (isInitial) {
            pendingInitialFile = future
        }

        ioExecutor.execute {
            val resolved = resolveUriToPayload(uri, intentMimeType)
            future.complete(resolved)

            if (!isInitial && resolved != null) {
                mainHandler.post {
                    val channel = fileChannel
                    if (channel != null) {
                        channel.invokeMethod("onFileOpened", resolved)
                    } else {
                        pendingInitialFile = CompletableFuture.completedFuture(resolved)
                    }
                }
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun extractUriFromIntent(intent: Intent): Uri? {
        intent.data?.let { return it }

        if (Intent.ACTION_SEND == intent.action) {
            val streamUri: Uri? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
            }
            if (streamUri != null) return streamUri
        }

        if (Intent.ACTION_SEND_MULTIPLE == intent.action) {
            val streamUris: ArrayList<Uri>? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
            }
            if (!streamUris.isNullOrEmpty()) return streamUris.first()
        }

        val clipData = intent.clipData
        if (clipData != null && clipData.itemCount > 0) {
            clipData.getItemAt(0)?.uri?.let { return it }
        }
        return null
    }

    private fun normalizeMimeType(mime: String?): String? {
        if (mime.isNullOrBlank()) return null
        val cleaned = mime.substringBefore(';').trim().lowercase()
        if (cleaned.isEmpty() || cleaned == "*/*") return null
        return cleaned
    }

    private fun resolveMimeType(uri: Uri, intentMimeType: String?): String? {
        val resolverMime = try {
            normalizeMimeType(contentResolver.getType(uri))
        } catch (_: Exception) {
            null
        }
        val fallbackMime = normalizeMimeType(intentMimeType)

        if (resolverMime != null && resolverMime != "application/octet-stream") {
            return resolverMime
        }
        if (fallbackMime != null && fallbackMime != "application/octet-stream") {
            return fallbackMime
        }
        return resolverMime ?: fallbackMime
    }

    private fun extensionForMimeType(mimeType: String?): String? {
        if (mimeType == null) return null
        return when (mimeType.lowercase()) {
            "application/pdf",
            "application/x-pdf",
            "application/acrobat",
            "application/vnd.pdf" -> ".pdf"

            "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
            "application/docx" -> ".docx"

            "application/msword",
            "application/doc",
            "application/vnd.ms-word",
            "application/x-msword" -> ".doc"

            "application/rtf", "text/rtf" -> ".rtf"
            "application/vnd.oasis.opendocument.text" -> ".odt"

            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" -> ".xlsx"
            "application/vnd.ms-excel" -> ".xls"
            "application/vnd.oasis.opendocument.spreadsheet" -> ".ods"
            "text/csv",
            "application/csv",
            "application/comma-separated-values" -> ".csv"

            "application/vnd.openxmlformats-officedocument.presentationml.presentation" -> ".pptx"
            "application/vnd.ms-powerpoint" -> ".ppt"
            "application/vnd.oasis.opendocument.presentation" -> ".odp"

            "application/zip", "application/x-zip-compressed" -> ".zip"
            "application/x-7z-compressed" -> ".7z"
            "application/x-rar-compressed",
            "application/vnd.rar",
            "application/rar" -> ".rar"
            "application/x-tar" -> ".tar"
            "application/gzip", "application/x-gzip" -> ".gz"

            "application/json" -> ".json"
            "application/xml", "text/xml" -> ".xml"
            "text/html" -> ".html"
            "text/markdown" -> ".md"
            "text/plain" -> ".txt"

            "image/jpeg" -> ".jpg"
            "image/png" -> ".png"
            "image/webp" -> ".webp"
            "image/gif" -> ".gif"
            "image/bmp" -> ".bmp"

            "video/mp4" -> ".mp4"
            "video/x-matroska" -> ".mkv"
            "audio/mpeg" -> ".mp3"
            "audio/wav", "audio/x-wav" -> ".wav"
            "audio/mp4" -> ".m4a"
            else -> {
                val ext = MimeTypeMap.getSingleton().getExtensionFromMimeType(mimeType)
                if (!ext.isNullOrBlank()) ".$ext" else null
            }
        }
    }

    private fun sanitizeFileName(rawName: String?): String {
        if (rawName.isNullOrBlank()) return ""
        val base = rawName.substringAfterLast('/').substringAfterLast('\\')
        return base.replace(Regex("[\\\\/:*?\"<>|\\x00-\\x1F]"), "_").trim()
    }

    private fun pruneOldExternalCache(rootDir: File) {
        try {
            val cutoffMs = System.currentTimeMillis() - 24L * 60L * 60L * 1000L
            rootDir.listFiles()?.forEach { child ->
                if (child.lastModified() < cutoffMs) {
                    child.deleteRecursively()
                }
            }
        } catch (_: Exception) {
        }
    }

    private fun resolveUriToPayload(uri: Uri, intentMimeType: String?): Map<String, String?>? {
        val mimeType = resolveMimeType(uri, intentMimeType)
        return try {
            if ("file".equals(uri.scheme, ignoreCase = true)) {
                val rawPath = uri.path
                if (!rawPath.isNullOrBlank()) {
                    val file = File(rawPath)
                    if (file.exists() && file.canRead()) {
                        return mapOf("path" to file.absolutePath, "mimeType" to mimeType)
                    }
                }
            }

            // Handle content:// URIs or unreadable file:// URIs by streaming to app cache
            var displayName: String? = null
            if ("content".equals(uri.scheme, ignoreCase = true)) {
                try {
                    contentResolver.query(
                        uri,
                        arrayOf(OpenableColumns.DISPLAY_NAME),
                        null,
                        null,
                        null
                    )?.use { cursor ->
                        val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (nameIndex != -1 && cursor.moveToFirst()) {
                            displayName = cursor.getString(nameIndex)
                        }
                    }
                } catch (_: Exception) {
                }
            }

            if (displayName.isNullOrBlank()) {
                displayName = uri.lastPathSegment
            }

            var safeName = sanitizeFileName(displayName)
            val inferredExt = extensionForMimeType(mimeType)
            val currentExt = safeName.substringAfterLast('.', "").lowercase()
            val hasUsableExtension = safeName.contains('.') &&
                currentExt.isNotEmpty() &&
                currentExt.length <= 10 &&
                currentExt != "tmp" &&
                currentExt != "bin"

            if (safeName.isBlank()) {
                safeName = "opened_file${inferredExt ?: ""}"
            } else if (!hasUsableExtension && inferredExt != null) {
                safeName = if (safeName.contains('.')) {
                    safeName.substringBeforeLast('.') + inferredExt
                } else {
                    "$safeName$inferredExt"
                }
            }

            val rootCacheDir = File(cacheDir, "opened_external")
            if (!rootCacheDir.exists()) {
                rootCacheDir.mkdirs()
            }
            pruneOldExternalCache(rootCacheDir)

            val sessionDir = File(rootCacheDir, System.currentTimeMillis().toString())
            sessionDir.mkdirs()
            val destinationFile = File(sessionDir, safeName)

            val inputStream = contentResolver.openInputStream(uri)
                ?: return mapOf(
                    "path" to null,
                    "mimeType" to mimeType,
                    "error" to "Source app denied read access to this file."
                )

            inputStream.use { input ->
                FileOutputStream(destinationFile).use { output ->
                    input.copyTo(output, bufferSize = 65536)
                }
            }

            mapOf("path" to destinationFile.absolutePath, "mimeType" to mimeType)
        } catch (e: Exception) {
            mapOf(
                "path" to null,
                "mimeType" to mimeType,
                "error" to (e.message ?: "Unable to open file from external app.")
            )
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, STORAGE_CHANNEL).setMethodCallHandler { call, result ->
            if (call.method == "getStorageInfo") {
                try {
                    val path = Environment.getExternalStorageDirectory().path
                    val stat = StatFs(path)
                    val blockSize = stat.blockSizeLong
                    val totalBlocks = stat.blockCountLong
                    val availableBlocks = stat.availableBlocksLong

                    val totalBytes = totalBlocks * blockSize
                    val freeBytes = availableBlocks * blockSize
                    val usedBytes = totalBytes - freeBytes

                    val map = mapOf(
                        "totalBytes" to totalBytes,
                        "usedBytes" to usedBytes,
                        "freeBytes" to freeBytes
                    )
                    result.success(map)
                } catch (e: Exception) {
                    result.error("STORAGE_ERROR", e.message, null)
                }
            } else {
                result.notImplemented()
            }
        }

        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, FILE_OPEN_CHANNEL)
        fileChannel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getInitialFile" -> {
                    val future = pendingInitialFile
                    pendingInitialFile = null
                    if (future == null) {
                        result.success(null)
                    } else {
                        future.whenComplete { payload, err ->
                            mainHandler.post {
                                if (err != null) {
                                    result.success(
                                        mapOf(
                                            "path" to null,
                                            "mimeType" to null,
                                            "error" to (err.message ?: "Failed to read file")
                                        )
                                    )
                                } else {
                                    result.success(payload)
                                }
                            }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, UPDATER_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "getAppVersion" -> {
                    try {
                        val pkgInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            packageManager.getPackageInfo(
                                packageName,
                                PackageManager.PackageInfoFlags.of(0)
                            )
                        } else {
                            @Suppress("DEPRECATION")
                            packageManager.getPackageInfo(packageName, 0)
                        }
                        val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                            pkgInfo.longVersionCode
                        } else {
                            @Suppress("DEPRECATION")
                            pkgInfo.versionCode.toLong()
                        }
                        result.success(
                            mapOf(
                                "versionName" to (pkgInfo.versionName ?: "0.0.0"),
                                "versionCode" to versionCode
                            )
                        )
                    } catch (e: Exception) {
                        result.error("VERSION_ERROR", e.message, null)
                    }
                }

                "getSupportedAbis" -> {
                    result.success(Build.SUPPORTED_ABIS.toList())
                }

                "canInstallPackages" -> {
                    val allowed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        packageManager.canRequestPackageInstalls()
                    } else {
                        true
                    }
                    result.success(allowed)
                }

                "openInstallPermissionSettings" -> {
                    try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            val intent = Intent(
                                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:$packageName")
                            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(intent)
                        }
                        result.success(true)
                    } catch (_: ActivityNotFoundException) {
                        try {
                            val fallback = Intent(
                                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                Uri.parse("package:$packageName")
                            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(fallback)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("SETTINGS_ERROR", e.message, null)
                        }
                    } catch (e: Exception) {
                        result.error("SETTINGS_ERROR", e.message, null)
                    }
                }

                "installApk" -> {
                    val apkPath = call.argument<String>("path")
                    if (apkPath.isNullOrBlank()) {
                        result.error("INVALID_PATH", "APK path is required.", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val updatesDir = File(cacheDir, "updates").canonicalFile
                        val apkFile = File(apkPath).canonicalFile
                        val expectedPrefix = updatesDir.path + File.separator
                        if (!apkFile.path.startsWith(expectedPrefix)) {
                            result.error(
                                "INVALID_PATH",
                                "APK must reside inside the app updates cache directory.",
                                null
                            )
                            return@setMethodCallHandler
                        }
                        if (!apkFile.exists() || !apkFile.isFile) {
                            result.error("FILE_NOT_FOUND", "Downloaded APK file was not found.", null)
                            return@setMethodCallHandler
                        }
                        if (!apkFile.name.lowercase().endsWith(".apk")) {
                            result.error("INVALID_FILE", "File is not an APK.", null)
                            return@setMethodCallHandler
                        }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                            !packageManager.canRequestPackageInstalls()
                        ) {
                            result.error(
                                "PERMISSION_REQUIRED",
                                "Permission to install unknown apps is required.",
                                null
                            )
                            return@setMethodCallHandler
                        }
                        val verificationError = verifyApkIdentityAndSignature(apkFile)
                        if (verificationError != null) {
                            result.error("INVALID_APK", verificationError, null)
                            return@setMethodCallHandler
                        }
                        val authority = "$packageName.updater_provider"
                        val apkUri = FileProvider.getUriForFile(this, authority, apkFile)
                        val installIntent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(apkUri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(installIntent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("INSTALL_ERROR", e.message ?: "Failed to launch installer.", null)
                    }
                }

                else -> result.notImplemented()
            }
        }
    }

    private fun extractSigningDigests(pkgInfo: PackageInfo): Set<String> {
        val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val signingInfo = pkgInfo.signingInfo ?: return emptySet()
            if (signingInfo.hasMultipleSigners()) {
                signingInfo.apkContentsSigners
            } else {
                signingInfo.signingCertificateHistory
            }
        } else {
            @Suppress("DEPRECATION")
            pkgInfo.signatures
        } ?: return emptySet()

        val md = MessageDigest.getInstance("SHA-256")
        return signatures.map { sig ->
            md.digest(sig.toByteArray()).joinToString("") { "%02x".format(it) }
        }.toSet()
    }

    private fun verifyApkIdentityAndSignature(apkFile: File): String? {
        return try {
            val sigFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                PackageManager.GET_SIGNING_CERTIFICATES
            } else {
                @Suppress("DEPRECATION")
                PackageManager.GET_SIGNATURES
            }

            val archiveInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                packageManager.getPackageArchiveInfo(
                    apkFile.absolutePath,
                    PackageManager.PackageInfoFlags.of(sigFlags.toLong())
                )
            } else {
                @Suppress("DEPRECATION")
                packageManager.getPackageArchiveInfo(apkFile.absolutePath, sigFlags)
            } ?: return "Downloaded file is not a valid Android APK."

            if (archiveInfo.packageName != packageName) {
                return "APK package ID does not match Viewdex."
            }

            val installedInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                packageManager.getPackageInfo(
                    packageName,
                    PackageManager.PackageInfoFlags.of(sigFlags.toLong())
                )
            } else {
                @Suppress("DEPRECATION")
                packageManager.getPackageInfo(packageName, sigFlags)
            }

            val installedDigests = extractSigningDigests(installedInfo)
            val archiveDigests = extractSigningDigests(archiveInfo)
            if (installedDigests.isEmpty() || archiveDigests.isEmpty()) {
                return "Could not verify APK signing certificate."
            }
            if (installedDigests.intersect(archiveDigests).isEmpty()) {
                return "APK signing certificate does not match the installed app."
            }
            null
        } catch (e: Exception) {
            e.message ?: "Failed to verify downloaded APK."
        }
    }
}
