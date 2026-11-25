package com.idrici.ai.saf

import android.content.Intent

/**
 * Part 3B1 — native SAF foundation. Pure data types and helpers, free of any
 * Android *method* call so they can run in plain JVM unit tests.
 */

/** Exception carrying a stable error code, surfaced to Dart as PlatformException.code. */
class SafException(val code: String, message: String) : Exception(message)

/** Stable error codes (PlatformException.code). See android_app/native/README.md. */
object SafErrors {
    const val INVALID_ARGUMENT = "INVALID_ARGUMENT"
    const val INVALID_URI = "INVALID_URI"
    const val NO_ACTIVITY = "NO_ACTIVITY"
    const val PICKER_BUSY = "PICKER_BUSY"
    const val PICKER_UNAVAILABLE = "PICKER_UNAVAILABLE"
    const val PERMISSION_DENIED = "PERMISSION_DENIED"
    const val STORAGE_UNAVAILABLE = "STORAGE_UNAVAILABLE"
    const val ACTIVITY_DESTROYED = "ACTIVITY_DESTROYED"
    const val UNEXPECTED = "UNEXPECTED"
}

/** Access status strings returned in the "status" key. */
object SafAccess {
    const val OK = "ok"
    const val READ_ONLY = "read_only"
    const val NO_FOLDER = "no_folder"
    const val INVALID_URI = "invalid_uri"
    const val NOT_PERSISTED = "not_persisted"
    const val REVOKED = "revoked"
    const val UNAVAILABLE = "unavailable"
}

/** One persisted tree permission as reported by Android. */
data class SafGrant(
    val uri: String,
    val read: Boolean,
    val write: Boolean,
    val persistedTimeMillis: Long
)

/** Result of reading the root document of a tree. */
data class SafProbe(
    val isDirectory: Boolean,
    val supportsCreate: Boolean
)

/** Boundary to Android's ContentResolver. Faked in unit tests. */
interface SafResolver {
    /** All persisted URI permissions of this app (any kind of URI). */
    fun persistedGrants(): List<SafGrant>

    /** May throw SecurityException. [flags] holds only READ and/or WRITE bits. */
    fun takePersistable(uri: String, flags: Int)

    /** May throw SecurityException when no such grant exists. */
    fun releasePersistable(uri: String, flags: Int)

    /** Reads the tree root document. Throws on any failure (see [SafFailure]). */
    fun probeTree(uri: String): SafProbe
}

object SafFlags {
    const val READ = Intent.FLAG_GRANT_READ_URI_PERMISSION
    const val WRITE = Intent.FLAG_GRANT_WRITE_URI_PERMISSION
    const val PERSISTABLE = Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
    const val READ_WRITE = READ or WRITE

    /** Keeps only the bits accepted by takePersistableUriPermission. */
    fun grantMask(returnedFlags: Int): Int = returnedFlags and READ_WRITE

    fun hasRead(flags: Int): Boolean = (flags and READ) != 0
    fun hasWrite(flags: Int): Boolean = (flags and WRITE) != 0
}

object SafUri {
    /**
     * True for a tree root URI as returned by ACTION_OPEN_DOCUMENT_TREE:
     * content://<authority>/tree/<id>. A document-inside-tree URI
     * (".../tree/<id>/document/<id>") is NOT a tree root and is rejected.
     */
    fun isTreeUri(value: String?): Boolean {
        if (value.isNullOrBlank()) return false
        val parsed = try {
            java.net.URI(value)
        } catch (e: java.net.URISyntaxException) {
            return false
        }
        if (!"content".equals(parsed.scheme, ignoreCase = true)) return false
        val authority = parsed.rawAuthority
        if (authority.isNullOrBlank()) return false
        val path = parsed.rawPath ?: return false
        if (!path.startsWith("/tree/")) return false
        if (path.length <= "/tree/".length) return false
        if (path.contains("/document/")) return false
        return true
    }
}

/** Classification of a failed storage operation. */
object SafFailure {
    /** SecurityException = permission lost; anything else = storage/provider unavailable. */
    fun accessFor(error: Throwable): String =
        if (error is SecurityException) SafAccess.REVOKED else SafAccess.UNAVAILABLE

    fun errorCodeFor(error: Throwable): String =
        if (error is SecurityException) SafErrors.PERMISSION_DENIED else SafErrors.STORAGE_UNAVAILABLE
}
