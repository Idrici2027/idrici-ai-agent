package com.idrici.ai.saf

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SafFlagsTest {
    @Test
    fun readAndWriteBitsAreKept() {
        assertEquals(SafFlags.READ_WRITE, SafFlags.grantMask(SafFlags.READ or SafFlags.WRITE))
    }

    @Test
    fun persistableBitIsStrippedBecauseTakePermissionRejectsIt() {
        val returned = SafFlags.READ or SafFlags.WRITE or SafFlags.PERSISTABLE
        assertEquals(SafFlags.READ_WRITE, SafFlags.grantMask(returned))
    }

    @Test
    fun readOnlyStaysReadOnly() {
        val mask = SafFlags.grantMask(SafFlags.READ or SafFlags.PERSISTABLE)
        assertTrue(SafFlags.hasRead(mask))
        assertFalse(SafFlags.hasWrite(mask))
    }

    @Test
    fun zeroFlagsGiveEmptyMask() {
        assertEquals(0, SafFlags.grantMask(0))
    }
}
