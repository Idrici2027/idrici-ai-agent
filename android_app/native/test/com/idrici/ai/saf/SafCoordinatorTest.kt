package com.idrici.ai.saf

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class SafCoordinatorTest {
    private val sd = FakeSafResolver.SD_TREE

    private fun newCoordinator(fake: FakeSafResolver) = SafCoordinator(fake)

    private fun expectCode(code: String, block: () -> Unit) {
        try {
            block()
            fail("Expected SafException $code")
        } catch (e: SafException) {
            assertEquals(code, e.code)
        }
    }

    // 8. Picker cancellation
    @Test
    fun cancelledPickerIsAResultNotAnError() {
        val fake = FakeSafResolver()
        val out = newCoordinator(fake).handlePickerResult(false, null, 0)
        assertEquals("cancelled", out["result"])
        assertTrue(fake.takeCalls.isEmpty())
    }

    @Test
    fun okResultWithoutUriCountsAsCancelled() {
        val fake = FakeSafResolver()
        val out = newCoordinator(fake).handlePickerResult(true, null, 0)
        assertEquals("cancelled", out["result"])
        assertTrue(fake.takeCalls.isEmpty())
    }

    // 3. Persisted permission acquisition
    @Test
    fun selectedFolderIsPersistedWithReadWrite() {
        val fake = FakeSafResolver()
        val flags = SafFlags.READ or SafFlags.WRITE or SafFlags.PERSISTABLE
        val out = newCoordinator(fake).handlePickerResult(true, sd, flags)
        assertEquals("selected", out["result"])
        assertEquals("ok", out["status"])
        assertEquals(true, out["canWrite"])
        assertEquals(listOf(Pair(sd, SafFlags.READ_WRITE)), fake.takeCalls)
    }

    // 2. Permission flag handling
    @Test
    fun readOnlyGrantIsReportedReadOnly() {
        val fake = FakeSafResolver()
        val out = newCoordinator(fake).handlePickerResult(true, sd, SafFlags.READ)
        assertEquals("read_only", out["status"])
        assertEquals(true, out["canRead"])
        assertEquals(false, out["canWrite"])
    }

    @Test
    fun missingFlagsFallBackFromReadWriteToRead() {
        val fake = FakeSafResolver()
        fake.takeBehavior = { _, flags ->
            if (flags == SafFlags.READ_WRITE) throw SecurityException("no write")
        }
        val out = newCoordinator(fake).handlePickerResult(true, sd, 0)
        assertEquals("selected", out["result"])
        assertEquals(
            listOf(Pair(sd, SafFlags.READ_WRITE), Pair(sd, SafFlags.READ)),
            fake.takeCalls
        )
        assertEquals("read_only", out["status"])
    }

    @Test
    fun refusedPermissionBecomesPermissionDenied() {
        val fake = FakeSafResolver()
        fake.takeBehavior = { _, _ -> throw SecurityException("refused") }
        expectCode(SafErrors.PERMISSION_DENIED) {
            newCoordinator(fake).handlePickerResult(true, sd, SafFlags.READ_WRITE)
        }
        assertTrue(fake.grants.isEmpty())
    }

    // 7. Invalid or inaccessible URI
    @Test
    fun nonFolderUriFromPickerIsRejected() {
        val fake = FakeSafResolver()
        expectCode(SafErrors.INVALID_URI) {
            newCoordinator(fake).handlePickerResult(true, "file:///sdcard/x", SafFlags.READ_WRITE)
        }
        assertTrue(fake.takeCalls.isEmpty())
    }

    @Test
    fun statusOfInvalidUri() {
        val out = newCoordinator(FakeSafResolver()).getStatus("not a uri")
        assertEquals("invalid_uri", out["status"])
        assertEquals(false, out["accessible"])
    }

    @Test
    fun statusOfUnavailableFolderWhenSdCardRemoved() {
        val fake = FakeSafResolver()
        fake.addGrant(sd)
        fake.probeBehavior = { throw FakeSafResolver.missing }
        val out = newCoordinator(fake).getStatus(sd)
        assertEquals("unavailable", out["status"])
        assertEquals(true, out["hasPersistedPermission"])
        assertEquals(false, out["accessible"])
    }

    @Test
    fun statusWhenRootIsNotADirectory() {
        val fake = FakeSafResolver()
        fake.addGrant(sd)
        fake.probeBehavior = { SafProbe(isDirectory = false, supportsCreate = false) }
        assertEquals("unavailable", newCoordinator(fake).getStatus(sd)["status"])
    }

    // 6. Missing or revoked permissions
    @Test
    fun statusWithoutPersistedPermission() {
        val out = newCoordinator(FakeSafResolver()).getStatus(sd)
        assertEquals("not_persisted", out["status"])
        assertEquals(true, out["folderSelected"])
        assertEquals(false, out["hasPersistedPermission"])
    }

    @Test
    fun statusWhenAccessWasRevoked() {
        val fake = FakeSafResolver()
        fake.addGrant(sd)
        fake.probeBehavior = { throw SecurityException("revoked") }
        val out = newCoordinator(fake).getStatus(sd)
        assertEquals("revoked", out["status"])
        assertEquals(false, out["accessible"])
    }

    @Test
    fun statusWhenGrantHasNoReadAccess() {
        val fake = FakeSafResolver()
        fake.addGrant(sd, read = false, write = true)
        assertEquals("revoked", newCoordinator(fake).getStatus(sd)["status"])
    }

    @Test
    fun statusWithoutAnyFolder() {
        val out = newCoordinator(FakeSafResolver()).getStatus(null)
        assertEquals("no_folder", out["status"])
        assertEquals(false, out["folderSelected"])
        assertEquals(0, out["persistedCount"])
    }

    @Test
    fun readableFolderWithoutCreateSupportIsReadOnly() {
        val fake = FakeSafResolver()
        fake.addGrant(sd)
        fake.probeBehavior = { SafProbe(isDirectory = true, supportsCreate = false) }
        val out = newCoordinator(fake).getStatus(sd)
        assertEquals("read_only", out["status"])
        assertEquals(true, out["accessible"])
        assertEquals(false, out["canWrite"])
    }

    // 4. Previously persisted permission retrieval
    @Test
    fun persistedPermissionsAreListedAndSurviveANewCoordinator() {
        val fake = FakeSafResolver()
        fake.addGrant(sd)
        fake.addGrant(FakeSafResolver.PRIMARY_TREE, read = true, write = false)
        fake.addGrant("content://media/external/images/media/5")
        val restarted = newCoordinator(fake)
        val list = restarted.getPersistedPermissions()
        assertEquals(2, list.size)
        assertEquals(sd, list[0]["uri"])
        assertEquals(false, list[1]["canWrite"])
        assertEquals("ok", restarted.getStatus(sd)["status"])
    }

    // 5. Permission release
    @Test
    fun releaseRemovesTheGrantWithItsOwnFlags() {
        val fake = FakeSafResolver()
        fake.addGrant(sd, read = true, write = true)
        val out = newCoordinator(fake).releasePermission(sd)
        assertEquals(true, out["released"])
        assertEquals(listOf(Pair(sd, SafFlags.READ_WRITE)), fake.releaseCalls)
        assertTrue(fake.grants.isEmpty())
    }

    @Test
    fun releaseOfUnknownFolderIsIdempotent() {
        val fake = FakeSafResolver()
        val out = newCoordinator(fake).releasePermission(sd)
        assertEquals(false, out["released"])
        assertEquals("not_persisted", out["status"])
        assertTrue(fake.releaseCalls.isEmpty())
    }

    @Test
    fun releaseRejectsMissingOrInvalidUri() {
        val c = newCoordinator(FakeSafResolver())
        expectCode(SafErrors.INVALID_ARGUMENT) { c.releasePermission(null) }
        expectCode(SafErrors.INVALID_URI) { c.releasePermission("file:///x") }
    }

    @Test
    fun releaseDoesNotTouchOtherFolders() {
        val fake = FakeSafResolver()
        fake.addGrant(sd)
        fake.addGrant(FakeSafResolver.PRIMARY_TREE)
        newCoordinator(fake).releasePermission(sd)
        assertEquals(1, fake.grants.size)
        assertFalse(fake.grants.any { it.uri == sd })
    }

    @Test
    fun infoReportsChannelVersion() {
        val out = newCoordinator(FakeSafResolver()).getInfo(27)
        assertEquals(1, out["channelVersion"])
        assertEquals(27, out["apiLevel"])
    }
}
