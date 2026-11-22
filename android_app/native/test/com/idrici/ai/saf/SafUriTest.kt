package com.idrici.ai.saf

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SafUriTest {
    @Test
    fun acceptsSdCardTreeUri() {
        assertTrue(SafUri.isTreeUri(FakeSafResolver.SD_TREE))
    }

    @Test
    fun acceptsPrimaryStorageTreeUri() {
        assertTrue(SafUri.isTreeUri(FakeSafResolver.PRIMARY_TREE))
    }

    @Test
    fun rejectsNullEmptyAndBlank() {
        assertFalse(SafUri.isTreeUri(null))
        assertFalse(SafUri.isTreeUri(""))
        assertFalse(SafUri.isTreeUri("   "))
    }

    @Test
    fun rejectsDocumentInsideTree() {
        val doc = FakeSafResolver.SD_TREE + "/document/1234-5678%3AIdriciBackup%2Fa.json"
        assertFalse(SafUri.isTreeUri(doc))
    }

    @Test
    fun rejectsWrongSchemeAndFilePaths() {
        assertFalse(SafUri.isTreeUri("file:///storage/1234-5678/Idrici"))
        assertFalse(SafUri.isTreeUri("/storage/1234-5678/Idrici"))
        assertFalse(SafUri.isTreeUri("https://example.com/tree/abc"))
    }

    @Test
    fun rejectsMissingAuthorityOrEmptyTreeId() {
        assertFalse(SafUri.isTreeUri("content:///tree/abc"))
        assertFalse(SafUri.isTreeUri("content://com.android.externalstorage.documents/tree/"))
        assertFalse(SafUri.isTreeUri("content://com.android.externalstorage.documents/other/abc"))
    }

    @Test
    fun rejectsMalformedUri() {
        assertFalse(SafUri.isTreeUri("content://auth/tree/has space"))
    }

    @Test
    fun failureClassificationSeparatesPermissionFromUnavailable() {
        assertEquals(SafAccess.REVOKED, SafFailure.accessFor(SecurityException("x")))
        assertEquals(SafAccess.UNAVAILABLE, SafFailure.accessFor(java.io.FileNotFoundException("x")))
        assertEquals(SafErrors.PERMISSION_DENIED, SafFailure.errorCodeFor(SecurityException("x")))
        assertEquals(SafErrors.STORAGE_UNAVAILABLE, SafFailure.errorCodeFor(IllegalStateException("x")))
    }
}
