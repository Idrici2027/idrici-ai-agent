package com.idrici.ai.saf

import android.content.ContentResolver
import android.net.Uri
import android.provider.OpenableColumns
import java.io.File
import java.util.UUID

/**
 * Manual project ZIP import (method "pickZip"). Copies the document the user
 * picked in Android's file browser (ACTION_OPEN_DOCUMENT) into the app's own
 * cache folder and returns the local path, so Dart can validate and read it.
 *
 * It reads only the one document the user chose, needs no persisted permission,
 * never touches the network and never writes outside the app cache folder.
 * Intentionally NOT covered by JVM unit tests (needs a device or Robolectric).
 */
class SafZipImporter(
    private val contentResolver: ContentResolver,
    cacheDir: File
) {
    private val importDir = File(cacheDir, IMPORT_FOLDER)

    /** Deletes leftovers of earlier imports. Safe to call at any time. */
    fun clearOld() {
        importDir.listFiles()?.forEach { f ->
            try { f.delete() } catch (_: Exception) {}
        }
    }

    fun import(uriString: String?, maxBytes: Long = MAX_BYTES): Map<String, Any?> {
        if (uriString.isNullOrBlank()) {
            throw SafException(SafErrors.INVALID_ARGUMENT, "A document uri is required.")
        }
        val uri = Uri.parse(uriString)
        if (!"content".equals(uri.scheme, ignoreCase = true)) {
            throw SafException(SafErrors.INVALID_URI, "The picker returned a non-document URI.")
        }
        clearOld()
        if (!importDir.isDirectory && !importDir.mkdirs()) {
            throw SafException(SafErrors.STORAGE_UNAVAILABLE, "Could not prepare the import folder.")
        }
        val target = File(importDir, "${UUID.randomUUID()}.zip")
        var copied = 0L
        try {
            val input = contentResolver.openInputStream(uri)
                ?: throw SafException(SafErrors.STORAGE_UNAVAILABLE, "Could not open the chosen file.")
            input.use { ins ->
                target.outputStream().use { out ->
                    val buffer = ByteArray(BUFFER_SIZE)
                    while (true) {
                        val n = ins.read(buffer)
                        if (n < 0) break
                        copied += n
                        if (copied > maxBytes) {
                            throw SafException(
                                SafErrors.INVALID_ARGUMENT,
                                "The chosen file is larger than $maxBytes bytes."
                            )
                        }
                        out.write(buffer, 0, n)
                    }
                }
            }
        } catch (e: SecurityException) {
            try { target.delete() } catch (_: Exception) {}
            throw SafException(SafErrors.PERMISSION_DENIED, e.message ?: "Access to the file was denied.")
        } catch (e: SafException) {
            try { target.delete() } catch (_: Exception) {}
            throw e
        } catch (e: Exception) {
            try { target.delete() } catch (_: Exception) {}
            throw SafException(SafErrors.STORAGE_UNAVAILABLE, e.message ?: "Copy failed.")
        }
        return mapOf(
            "result" to SafCoordinator.RESULT_SELECTED,
            "path" to target.absolutePath,
            "displayName" to displayName(uri),
            "size" to copied
        )
    }

    private fun displayName(uri: Uri): String {
        try {
            contentResolver.query(
                uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null
            )?.use { c ->
                if (c.moveToFirst()) {
                    val name = c.getString(0)
                    if (!name.isNullOrBlank()) return name
                }
            }
        } catch (_: Exception) {
            // The name is only a label; fall through to a fixed one.
        }
        return "project.zip"
    }

    companion object {
        const val IMPORT_FOLDER = "nasiyah_import"
        const val MAX_BYTES = 512L * 1024 * 1024
        private const val BUFFER_SIZE = 64 * 1024
    }
}
