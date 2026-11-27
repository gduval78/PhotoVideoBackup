package gduvalsc.pvb.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class GalleryAccessTests {
    @Test fun limitedOnlyWithSelectedGrantOnAndroid14() {
        assertTrue(GalleryAccess.isLimited(34, imagesGranted = false, videoGranted = false, selectedGranted = true))
        assertFalse(GalleryAccess.isLimited(34, imagesGranted = true, videoGranted = true, selectedGranted = true))
        assertFalse(GalleryAccess.isLimited(34, imagesGranted = false, videoGranted = false, selectedGranted = false))
        assertFalse(GalleryAccess.isLimited(33, imagesGranted = false, videoGranted = false, selectedGranted = true))
    }

    @Test fun destinationsAreJoined() {
        assertEquals("SSD, NAS", GalleryAccess.joinedDestinations(listOf(" SSD ", "", "NAS")))
        assertNull(GalleryAccess.joinedDestinations(listOf(" ", "")))
    }
}
