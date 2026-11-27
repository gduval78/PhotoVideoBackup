package gduvalsc.pvb.core

/** Whether the user granted the whole photo library or only a selection ("Select photos", Android 14+). */
object GalleryAccess {
    /**
     * Limited access: SDK 34+, the "selected photos" permission is granted and neither full media permission is.
     * Below 34 the user can only grant everything or nothing.
     */
    fun isLimited(sdk: Int, imagesGranted: Boolean, videoGranted: Boolean, selectedGranted: Boolean): Boolean =
        sdk >= 34 && selectedGranted && !imagesGranted && !videoGranted

    /** The destination labels joined by ", ", or null when there is none to show. */
    fun joinedDestinations(names: List<String>): String? =
        names.map { it.trim() }.filter { it.isNotEmpty() }.takeIf { it.isNotEmpty() }?.joinToString(", ")
}
