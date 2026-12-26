package com.example.my_blood_pressure

import android.app.Activity
import android.content.Intent
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.graphics.drawable.Icon
import android.net.Uri
import android.Manifest
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var pendingOpenAdd = false
    private var pendingCsvResult: MethodChannel.Result? = null
    private var pendingLocationResult: MethodChannel.Result? = null

    companion object {
        const val ACTION_ADD_RECORD = "com.example.my_blood_pressure.ADD_RECORD"
        const val EXTRA_OPEN_ADD = "open_add_record"
        private const val CHANNEL = "my_blood_pressure/shortcut"
        private const val REQ_PICK_CSV = 1001
        private const val REQ_LOCATION = 1002
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        channel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "consumeInitialOpenAdd" -> {
                    val value = pendingOpenAdd || isAddIntent(intent)
                    pendingOpenAdd = false
                    result.success(value)
                }
                "requestPinShortcut" -> result.success(requestPinShortcut())
                "pickCsvFile" -> pickCsvFile(result)
                "getCoarseLocation" -> getCoarseLocation(result)
                else -> result.notImplemented()
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (isAddIntent(intent)) {
            // App already running: tell Dart to jump straight to the add screen.
            channel?.invokeMethod("openAddRecord", null)
        }
    }

    private fun isAddIntent(intent: Intent?): Boolean {
        if (intent == null) return false
        return intent.action == ACTION_ADD_RECORD ||
            intent.getBooleanExtra(EXTRA_OPEN_ADD, false)
    }

    /** Ask the launcher to pin a home-screen shortcut that opens the add screen. */
    private fun requestPinShortcut(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        val manager = getSystemService(ShortcutManager::class.java) ?: return false
        if (!manager.isRequestPinShortcutSupported) return false

        val intent = Intent(this, MainActivity::class.java).apply {
            action = ACTION_ADD_RECORD
            putExtra(EXTRA_OPEN_ADD, true)
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val shortcut = ShortcutInfo.Builder(this, "add_record_pinned")
            .setShortLabel("新增血压")
            .setLongLabel("新增血压记录")
            .setIcon(Icon.createWithResource(this, R.mipmap.launcher_icon))
            .setIntent(intent)
            .build()
        return manager.requestPinShortcut(shortcut, null)
    }

    /**
     * Coarse location for local temperature. Requests
     * ACCESS_COARSE_LOCATION if needed; returns {lat, lon} or null
     * (denied / unavailable) so Dart can fall back to a default place.
     */
    private fun getCoarseLocation(result: MethodChannel.Result) {
        if (checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION)
            != PackageManager.PERMISSION_GRANTED
        ) {
            if (pendingLocationResult != null) {
                result.success(null)
                return
            }
            pendingLocationResult = result
            requestPermissions(
                arrayOf(Manifest.permission.ACCESS_COARSE_LOCATION),
                REQ_LOCATION
            )
            return
        }
        deliverLocation(result)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQ_LOCATION) return
        val result = pendingLocationResult ?: return
        pendingLocationResult = null
        if (grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        ) {
            deliverLocation(result)
        } else {
            result.success(null)
        }
    }

    private fun deliverLocation(result: MethodChannel.Result) {
        try {
            val manager = getSystemService(LocationManager::class.java)
            if (manager == null) {
                result.success(null)
                return
            }
            var best: Location? = null
            for (provider in listOf(
                LocationManager.NETWORK_PROVIDER,
                LocationManager.PASSIVE_PROVIDER,
                LocationManager.GPS_PROVIDER
            )) {
                try {
                    val loc = manager.getLastKnownLocation(provider)
                    if (loc != null &&
                        (best == null || loc.time > best.time)
                    ) {
                        best = loc
                    }
                } catch (_: Exception) {
                }
            }
            // A fix from the last 30 minutes is plenty for temperature.
            if (best != null &&
                System.currentTimeMillis() - best.time < 30 * 60 * 1000
            ) {
                result.success(
                    mapOf("lat" to best.latitude, "lon" to best.longitude)
                )
                return
            }
            // Otherwise ask the network provider for one fresh fix.
            var done = false
            val listener = object : LocationListener {
                override fun onLocationChanged(location: Location) {
                    if (done) return
                    done = true
                    try {
                        manager.removeUpdates(this)
                    } catch (_: Exception) {
                    }
                    result.success(
                        mapOf(
                            "lat" to location.latitude,
                            "lon" to location.longitude
                        )
                    )
                }

                @Deprecated("Deprecated in Java")
                override fun onStatusChanged(
                    provider: String?,
                    status: Int,
                    extras: android.os.Bundle?
                ) {
                }

                override fun onProviderEnabled(provider: String) {}
                override fun onProviderDisabled(provider: String) {}
            }
            Handler(Looper.getMainLooper()).postDelayed({
                if (!done) {
                    done = true
                    try {
                        manager.removeUpdates(listener)
                    } catch (_: Exception) {
                    }
                    // Fall back to the stale fix if we have one.
                    if (best != null) {
                        result.success(
                            mapOf(
                                "lat" to best.latitude,
                                "lon" to best.longitude
                            )
                        )
                    } else {
                        result.success(null)
                    }
                }
            }, 8000)
            manager.requestLocationUpdates(
                LocationManager.NETWORK_PROVIDER, 0L, 0f, listener
            )
        } catch (_: Exception) {
            result.success(null)
        }
    }

    /** Let the user pick a CSV file (e.g. exported from the old version). */
    private fun pickCsvFile(result: MethodChannel.Result) {
        if (pendingCsvResult != null) {
            result.error("busy", "已有文件选择进行中", null)
            return
        }
        pendingCsvResult = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(
                Intent.EXTRA_MIME_TYPES,
                arrayOf("text/csv", "text/comma-separated-values", "text/plain")
            )
        }
        try {
            startActivityForResult(intent, REQ_PICK_CSV)
        } catch (e: Exception) {
            pendingCsvResult = null
            result.error("no_picker", "无法打开文件选择器: ${e.message}", null)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQ_PICK_CSV) return
        val result = pendingCsvResult ?: return
        pendingCsvResult = null
        if (resultCode != Activity.RESULT_OK) {
            result.success(null)
            return
        }
        val uri: Uri? = data?.data
        if (uri == null) {
            result.success(null)
            return
        }
        try {
            val text = contentResolver.openInputStream(uri)?.bufferedReader(Charsets.UTF_8)?.readText()
            result.success(text)
        } catch (e: Exception) {
            result.error("read_failed", "读取文件失败: ${e.message}", null)
        }
    }
}
