package com.idrici.ai.saf

import android.content.ContentResolver
import android.net.Uri
import android.provider.DocumentsContract
import java.io.File

/**
 * C8 — copies a local file into a SAF tree chosen by the user (method
 * "writeFile"). Uses DocumentsContract only (API 21+). Never overwrites: if the
 * name exists the provider picks a unique name.
 */
class SafFileWriter(private val contentResolver: ContentResolver) {

    // C58: mimeType is optional; null/blank keeps the previous behaviour (application/zip).
    fun write(
        treeUri: String?,
        fileName: String?,
        sourcePath: String?,
        mimeType: String? = null
    ): Map<String, Any?> {
        if (treeUri.isNullOrBlank() || fileName.isNullOrBlank() || sourcePath.isNullOrBlank()) {
            throw SafException(SafErrors.INVALID_ARGUMENT, "uri, fileName and sourcePath are required.")
        }
        val source = File(sourcePath)
        if (!source.isFile) {
            throw SafException(SafErrors.INVALID_ARGUMENT, "Source file not found.")
        }
        val tree = Uri.parse(treeUri)
        val parent = DocumentsContract.buildDocumentUriUsingTree(
            tree, DocumentsContract.getTreeDocumentId(tree)
        )
        val doc = DocumentsContract.createDocument(
            contentResolver, parent,
            if (mimeType.isNullOrBlank()) "application/zip" else mimeType,
            fileName
        ) ?: throw SafException(SafErrors.STORAGE_UNAVAILABLE, "Could not create the file.")
        try {
            val out = contentResolver.openOutputStream(doc)
                ?: throw SafException(SafErrors.STORAGE_UNAVAILABLE, "Could not open the file.")
            out.use { o -> source.inputStream().use { it.copyTo(o) } }
        } catch (e: Exception) {
            try { DocumentsContract.deleteDocument(contentResolver, doc) } catch (_: Exception) {}
            if (e is SafException) throw e
            throw SafException(SafErrors.STORAGE_UNAVAILABLE, e.message ?: "Write failed.")
        }
        return mapOf("written" to true, "documentUri" to doc.toString())
    }
}
