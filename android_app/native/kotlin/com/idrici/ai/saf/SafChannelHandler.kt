package com.idrici.ai.saf

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Part 3B1 — platform channel "idrici/saf". Contract: android_app/native/README.md.
 *
 * Methods: getInfo, pickFolder, getPersistedPermissions, getStatus,
 * releasePermission. Statuses (cancelled, revoked, unavailable, ...) are
 * returned as data; only programming/system failures become PlatformException.
 */
class SafChannelHandler(
    private val activity: Activity,
    messenger: BinaryMessenger
) : MethodChannel.MethodCallHandler {

    private val channel = MethodChannel(messenger, CHANNEL)
    private val coordinator =
        SafCoordinator(AndroidSafResolver(activity.applicationContext.contentResolver))
    private var pendingPick: MethodChannel.Result? = null

    fun register() {
        channel.setMethodCallHandler(this)
    }

    /** Call when the engine is cleaned up. Answers a still-pending picker call. */
    fun dispose() {
        channel.setMethodCallHandler(null)
        val pending = pendingPick
        pendingPick = null
        if (pending != null) {
            try {
                pending.error(SafErrors.ACTIVITY_DESTROYED, "The activity was destroyed.", null)
            } catch (e: Exception) {
                // The engine is going away; nobody is listening any more.
            }
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "getInfo" -> result.success(coordinator.getInfo(Build.VERSION.SDK_INT))
                "pickFolder" -> startPicker(result)
                "getPersistedPermissions" -> result.success(coordinator.getPersistedPermissions())
                "getStatus" -> result.success(coordinator.getStatus(call.argument<String>("uri")))
                "releasePermission" ->
                    result.success(coordinator.releasePermission(call.argument<String>("uri")))
                "writeFile" -> result.success(
                    SafFileWriter(activity.applicationContext.contentResolver).write(
                        call.argument<String>("uri"),
                        call.argument<String>("fileName"),
                        call.argument<String>("sourcePath")
                    )
                )
                else -> result.notImplemented()
            }
        } catch (e: SafException) {
            result.error(e.code, e.message, null)
        } catch (e: ClassCastException) {
            result.error(SafErrors.INVALID_ARGUMENT, "Invalid argument type.", null)
        } catch (e: Exception) {
            result.error(SafErrors.UNEXPECTED, e.message, null)
        }
    }

    private fun startPicker(result: MethodChannel.Result) {
        if (pendingPick != null) {
            result.error(SafErrors.PICKER_BUSY, "A folder picker is already open.", null)
            return
        }
        if (activity.isFinishing) {
            result.error(SafErrors.NO_ACTIVITY, "The activity is finishing.", null)
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(
            SafFlags.READ or SafFlags.WRITE or SafFlags.PERSISTABLE
        )
        pendingPick = result
        try {
            activity.startActivityForResult(intent, REQUEST_CODE_PICK_TREE)
        } catch (e: ActivityNotFoundException) {
            pendingPick = null
            result.error(
                SafErrors.PICKER_UNAVAILABLE,
                "This device has no folder picker (ACTION_OPEN_DOCUMENT_TREE).",
                null
            )
        }
    }

    /** Returns true when the request code belongs to this handler. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_CODE_PICK_TREE) return false
        val pending = pendingPick ?: return true
        pendingPick = null
        try {
            val outcome = coordinator.handlePickerResult(
                resultOk = resultCode == Activity.RESULT_OK,
                uri = data?.data?.toString(),
                returnedFlags = data?.flags ?: 0
            )
            pending.success(outcome)
        } catch (e: SafException) {
            pending.error(e.code, e.message, null)
        } catch (e: Exception) {
            pending.error(SafErrors.UNEXPECTED, e.message, null)
        }
        return true
    }

    companion object {
        const val CHANNEL = "idrici/saf"
        const val REQUEST_CODE_PICK_TREE = 7505
    }
}
