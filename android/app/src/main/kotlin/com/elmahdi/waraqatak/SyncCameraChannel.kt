package com.elmahdi.waraqatak

import android.Manifest
import android.app.Activity
import android.app.admin.DevicePolicyManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.SensorPrivacyManager
import android.hardware.camera2.CameraManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Camera access for the pairing QR scan screen (docs/ANDROID_SYNC_NOTES.md
 * "QR scanning"):
 * - state: permission (granted / denied / permanently_denied / restricted),
 *   number of cameras, whether the system camera privacy switch exists.
 * - request: the runtime CAMERA request, answered through
 *   [onRequestPermissionsResult] (MainActivity forwards it).
 * - openSettings: the app's system settings page.
 * - log: one line to logcat with the fixed tag [TAG]. Only codes matching
 *   [CODE] are written; never keys, tokens, link text or personal data.
 */
class SyncCameraChannel(private val activity: Activity, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler {

    private val channel = MethodChannel(messenger, NAME)
    private var pending: MethodChannel.Result? = null

    init {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "state" -> result.success(state())
            "request" -> request(result)
            "openSettings" -> result.success(openSettings())
            "log" -> {
                log(call.argument<String>("code") ?: "")
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun granted(): Boolean =
        activity.checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

    private fun prefs() = activity.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun permission(): String {
        if (cameraDisabledByPolicy()) return "restricted"
        if (granted()) return "granted"
        // Android tells "permanently denied" apart only after one request:
        // asked before and no rationale to show means "don't ask again".
        val asked = prefs().getBoolean(KEY_ASKED, false)
        val rationale = activity.shouldShowRequestPermissionRationale(Manifest.permission.CAMERA)
        return if (asked && !rationale) "permanently_denied" else "denied"
    }

    private fun cameraDisabledByPolicy(): Boolean = try {
        val dpm = activity.getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager
        dpm.getCameraDisabled(null)
    } catch (e: Exception) {
        false
    }

    private fun cameraCount(): Int = try {
        (activity.getSystemService(Context.CAMERA_SERVICE) as CameraManager).cameraIdList.size
    } catch (e: Exception) {
        -1
    }

    /** Whether the device has the system camera privacy switch (Android 12+).
     *  Its on/off state is not readable by apps. */
    private fun privacyToggleSupported(): Boolean = try {
        if (Build.VERSION.SDK_INT >= 33) {
            activity.getSystemService(SensorPrivacyManager::class.java)
                .supportsSensorToggle(SensorPrivacyManager.TOGGLE_TYPE_SOFTWARE, SensorPrivacyManager.Sensors.CAMERA)
        } else if (Build.VERSION.SDK_INT >= 31) {
            activity.getSystemService(SensorPrivacyManager::class.java)
                .supportsSensorToggle(SensorPrivacyManager.Sensors.CAMERA)
        } else {
            false
        }
    } catch (e: Exception) {
        false
    }

    private fun state(): Map<String, Any> = mapOf(
        "permission" to permission(),
        "cameras" to cameraCount(),
        "privacyToggle" to privacyToggleSupported(),
    )

    private fun request(result: MethodChannel.Result) {
        if (granted()) {
            result.success("granted")
            return
        }
        if (cameraDisabledByPolicy()) {
            result.success("restricted")
            return
        }
        if (pending != null) {
            result.error("request_ongoing", null, null)
            return
        }
        pending = result
        prefs().edit().putBoolean(KEY_ASKED, true).apply()
        activity.requestPermissions(arrayOf(Manifest.permission.CAMERA), REQUEST_CODE)
    }

    /** Called by MainActivity; true when the result was ours. */
    fun onRequestPermissionsResult(requestCode: Int, grantResults: IntArray): Boolean {
        if (requestCode != REQUEST_CODE) return false
        val r = pending ?: return true
        pending = null
        // Empty results: the request was interrupted (activity recreated).
        r.success(if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) "granted" else permission())
        return true
    }

    private fun openSettings(): Boolean = try {
        activity.startActivity(
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", activity.packageName, null))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        )
        true
    } catch (e: Exception) {
        false
    }

    companion object {
        const val NAME = "com.elmahdi.waraqatak/sync_camera"
        const val TAG = "WaraqatakSync"
        const val REQUEST_CODE = 0x5C41
        private const val PREFS = "sync_camera"
        private const val KEY_ASKED = "camera_asked"
        private val CODE = Regex("^[a-z0-9_]{1,48}$")

        fun log(code: String) {
            Log.i(TAG, if (CODE.matches(code)) code else "other")
        }
    }
}
