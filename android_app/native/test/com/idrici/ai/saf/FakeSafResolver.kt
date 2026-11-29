package com.idrici.ai.saf

import java.io.FileNotFoundException

/** In-memory [SafResolver] for JVM unit tests. */
class FakeSafResolver : SafResolver {
    val grants = mutableListOf<SafGrant>()
    val takeCalls = mutableListOf<Pair<String, Int>>()
    val releaseCalls = mutableListOf<Pair<String, Int>>()

    /** Return normally to accept; throw to refuse. */
    var takeBehavior: (String, Int) -> Unit = { _, _ -> }
    var probeBehavior: (String) -> SafProbe = { SafProbe(isDirectory = true, supportsCreate = true) }

    override fun persistedGrants(): List<SafGrant> = grants.toList()

    override fun takePersistable(uri: String, flags: Int) {
        takeCalls.add(Pair(uri, flags))
        takeBehavior(uri, flags)
        grants.removeAll { it.uri == uri }
        grants.add(
            SafGrant(
                uri = uri,
                read = SafFlags.hasRead(flags),
                write = SafFlags.hasWrite(flags),
                persistedTimeMillis = 1000L
            )
        )
    }

    override fun releasePersistable(uri: String, flags: Int) {
        releaseCalls.add(Pair(uri, flags))
        if (grants.none { it.uri == uri }) throw SecurityException("No permission for $uri")
        grants.removeAll { it.uri == uri }
    }

    override fun probeTree(uri: String): SafProbe = probeBehavior(uri)

    fun addGrant(uri: String, read: Boolean = true, write: Boolean = true) {
        grants.add(SafGrant(uri, read, write, 1000L))
    }

    companion object {
        const val SD_TREE = "content://com.android.externalstorage.documents/tree/1234-5678%3AIdriciBackup"
        const val PRIMARY_TREE = "content://com.android.externalstorage.documents/tree/primary%3ADocuments"
        val missing = FileNotFoundException("Missing file")
    }
}
