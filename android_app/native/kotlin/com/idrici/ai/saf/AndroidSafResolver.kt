package com.idrici.ai.saf

import android.content.ContentResolver
import android.net.Uri
import android.provider.DocumentsContract
import java.io.FileNotFoundException

/**
 * Real [SafResolver] backed by ContentResolver. Uses only DocumentsContract
 * APIs available since API 21, so it works on Android 8.1 (API 27).
 *
 * Intentionally NOT covered by JVM unit tests (needs a device or Robolectric).
 */
class AndroidSafResolver(private val contentResolver: ContentResolver) : SafResolver {

    override fun persistedGrants(): List<SafGrant> =
        contentResolver.persistedUriPermissions.map {
            SafGrant(
                uri = it.uri.toString(),
                read = it.isReadPermission,
                write = it.isWritePermission,
                persistedTimeMillis = it.persistedTime
            )
        }

    override fun takePersistable(uri: String, flags: Int) {
        contentResolver.takePersistableUriPermission(Uri.parse(uri), flags)
    }

    override fun releasePersistable(uri: String, flags: Int) {
        contentResolver.releasePersistableUriPermission(Uri.parse(uri), flags)
    }

    /**
     * Reads the root document of the tree (id, mime type, flags). It never
     * opens or lists children and never touches any database file.
     */
    override fun probeTree(uri: String): SafProbe {
        val tree = Uri.parse(uri)
        val documentUri = DocumentsContract.buildDocumentUriUsingTree(
            tree,
            DocumentsContract.getTreeDocumentId(tree)
        )
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_FLAGS
        )
        val cursor = contentResolver.query(documentUri, projection, null, null, null)
            ?: throw FileNotFoundException("Provider returned no data for the folder.")
        cursor.use { c ->
            if (!c.moveToFirst()) {
                throw FileNotFoundException("Folder root document not found.")
            }
            val mime = c.getString(0)
            val documentFlags = c.getInt(1)
            return SafProbe(
                isDirectory = mime == DocumentsContract.Document.MIME_TYPE_DIR,
                supportsCreate =
                    (documentFlags and DocumentsContract.Document.FLAG_DIR_SUPPORTS_CREATE) != 0
            )
        }
    }
}
