package com.idrici.ai.saf

/**
 * Part 3B1 — SAF logic with no dependency on Activity or Intent, so it is
 * unit-testable on the JVM with a fake [SafResolver].
 *
 * It never touches SQLite and never reads or writes files: it only manages
 * folder permissions and reports access status.
 */
class SafCoordinator(private val resolver: SafResolver) {

    fun getInfo(apiLevel: Int): Map<String, Any?> = mapOf(
        "channelVersion" to CHANNEL_VERSION,
        "apiLevel" to apiLevel
    )

    /** Persisted permissions that are tree-root URIs. */
    fun getPersistedPermissions(): List<Map<String, Any?>> =
        treeGrants().map {
            mapOf(
                "uri" to it.uri,
                "canRead" to it.read,
                "canWrite" to it.write,
                "persistedTimeMillis" to it.persistedTimeMillis
            )
        }

    /**
     * Status of [uri]. A blank/absent uri means "no folder chosen yet".
     * Never throws for permission or storage problems: they become a status.
     */
    fun getStatus(uri: String?): Map<String, Any?> {
        val grants = treeGrants()
        val extra: Map<String, Any?> = mapOf("persistedCount" to grants.size)
        return describe(uri, grants) + extra
    }

    private fun describe(uri: String?, grants: List<SafGrant>): Map<String, Any?> {
        if (uri.isNullOrBlank()) {
            return statusMap(
                uri = null,
                folderSelected = false,
                hasPersisted = grants.isNotEmpty(),
                accessible = false,
                canRead = false,
                canWrite = false,
                status = SafAccess.NO_FOLDER,
                message = "No folder has been selected."
            )
        }
        if (!SafUri.isTreeUri(uri)) {
            return statusMap(
                uri, true, false, false, false, false,
                SafAccess.INVALID_URI, "The value is not a folder (tree) URI."
            )
        }
        val grant = grants.firstOrNull { it.uri == uri }
        if (grant == null) {
            return statusMap(
                uri, true, false, false, false, false,
                SafAccess.NOT_PERSISTED, "No persisted permission for this folder."
            )
        }
        if (!grant.read) {
            return statusMap(
                uri, true, true, false, false, false,
                SafAccess.REVOKED, "The persisted permission has no read access."
            )
        }
        val probe = try {
            resolver.probeTree(uri)
        } catch (e: Exception) {
            val access = SafFailure.accessFor(e)
            val text = if (access == SafAccess.REVOKED) {
                "Access to the folder was revoked."
            } else {
                "The folder or its storage is unavailable."
            }
            return statusMap(
                uri, true, true, false, false, false, access, text
            )
        }
        if (!probe.isDirectory) {
            return statusMap(
                uri, true, true, false, false, false,
                SafAccess.UNAVAILABLE, "The selected item is not a folder."
            )
        }
        val canWrite = grant.write && probe.supportsCreate
        return statusMap(
            uri, true, true, true, true, canWrite,
            if (canWrite) SafAccess.OK else SafAccess.READ_ONLY,
            if (canWrite) "Folder is readable and writable." else "Folder is read-only."
        )
    }

    /**
     * Handles the picker outcome. Cancellation is a normal result, not an error.
     * [returnedFlags] are the flags of the result Intent.
     */
    fun handlePickerResult(
        resultOk: Boolean,
        uri: String?,
        returnedFlags: Int
    ): Map<String, Any?> {
        if (!resultOk || uri.isNullOrBlank()) {
            return mapOf<String, Any?>("result" to RESULT_CANCELLED)
        }
        if (!SafUri.isTreeUri(uri)) {
            throw SafException(SafErrors.INVALID_URI, "The picker returned a non-folder URI.")
        }
        val mask = SafFlags.grantMask(returnedFlags)
        // Some devices return no grant flags: try read+write, then read only.
        val attempts = if (mask == 0) {
            listOf(SafFlags.READ_WRITE, SafFlags.READ)
        } else {
            listOf(mask)
        }
        var taken = false
        var lastError: SecurityException? = null
        for (flags in attempts) {
            try {
                resolver.takePersistable(uri, flags)
                taken = true
                break
            } catch (e: SecurityException) {
                lastError = e
            }
        }
        if (!taken) {
            throw SafException(
                SafErrors.PERMISSION_DENIED,
                "Android refused to persist the folder permission: ${lastError?.message}"
            )
        }
        if (treeGrants().none { it.uri == uri }) {
            throw SafException(
                SafErrors.PERMISSION_DENIED,
                "The permission was not recorded by Android."
            )
        }
        val selected: Map<String, Any?> = mapOf("result" to RESULT_SELECTED)
        return selected + getStatus(uri)
    }

    /**
     * Releases a persisted permission. Idempotent: no grant -> released=false.
     * Deletes nothing in the folder.
     */
    fun releasePermission(uri: String?): Map<String, Any?> {
        if (uri.isNullOrBlank()) {
            throw SafException(SafErrors.INVALID_ARGUMENT, "A folder uri is required.")
        }
        if (!SafUri.isTreeUri(uri)) {
            throw SafException(SafErrors.INVALID_URI, "The value is not a folder (tree) URI.")
        }
        val grant = treeGrants().firstOrNull { it.uri == uri }
            ?: return mapOf(
                "uri" to uri,
                "released" to false,
                "status" to SafAccess.NOT_PERSISTED
            )
        var flags = 0
        if (grant.read) flags = flags or SafFlags.READ
        if (grant.write) flags = flags or SafFlags.WRITE
        try {
            resolver.releasePersistable(uri, flags)
        } catch (e: SecurityException) {
            // The grant vanished between the listing and the release.
            return mapOf(
                "uri" to uri,
                "released" to false,
                "status" to SafAccess.NOT_PERSISTED
            )
        }
        return mapOf("uri" to uri, "released" to true, "status" to SafAccess.NOT_PERSISTED)
    }

    private fun treeGrants(): List<SafGrant> =
        resolver.persistedGrants().filter { SafUri.isTreeUri(it.uri) }

    private fun statusMap(
        uri: String?,
        folderSelected: Boolean,
        hasPersisted: Boolean,
        accessible: Boolean,
        canRead: Boolean,
        canWrite: Boolean,
        status: String,
        message: String
    ): Map<String, Any?> = mapOf(
        "uri" to uri,
        "folderSelected" to folderSelected,
        "hasPersistedPermission" to hasPersisted,
        "accessible" to accessible,
        "canRead" to canRead,
        "canWrite" to canWrite,
        "status" to status,
        "message" to message
    )

    companion object {
        const val CHANNEL_VERSION = 1
        const val RESULT_SELECTED = "selected"
        const val RESULT_CANCELLED = "cancelled"
    }
}
