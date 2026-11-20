# PhotoVideoBackup iOS — LUT Grade

All paths in these notes are relative to the repository root.

## Browse tab — LUT Grade feature
- `LUTStore` (`Modules/LUT/LUTManager.swift`) — `@Observable @MainActor` singleton. Imports `.cube` files to `Documents/LUTs/`. Parsed via `LUTStore.parseCube(at:)` (nonisolated static, can run on any thread). Applies via `CIColorCubeWithColorSpace` filter.
- `LUT assignments` persisted in UserDefaults `"PhotoVideoBackup.lut.assignments"` as `[String: String]` — key = device folder `lastPathComponent`, value = LUT filename.
- `VideoGradingEngine` (`Modules/LUT/VideoGradingEngine.swift`) — `final class` (was actor, changed to class since `run`/`grade` are stateless). Grades `.mp4` and `.mov` files only. Creates `AVMutableVideoComposition` + `AVAssetExportSession` (HEVC preset). Output goes to `DeviceFolder (Graded)/` mirroring the original path. Already-graded files are skipped.
- **Grading requires Pro** (`StoreManager.shared.isPremium`). Free users tapping Grade see the paywall sheet. Real-time LUT preview in `VideoFullScreenView` is free.
- Grading state is exposed on `BackupBrowserViewModel` as `gradingState: GradingState?` and `gradingDeviceFolder: URL?` — `DeviceFolderView` checks `gradingDeviceFolder == folder` to show progress for the right folder only.
- Grade button is disabled while `gradingState?.isFinished == false` (active grading only — re-enables after completion).
- `folderListVersion: Int` on `BackupBrowserViewModel` increments when grading completes, causing `BackupBrowserView` and `DeviceFolderView` to re-enumerate the filesystem so the new `(Graded)` sibling folder appears immediately without manual refresh.
- Folders whose `lastPathComponent.hasSuffix(" (Graded)")` do not show the LUT Grade section in `DeviceFolderView`.
- `activeLUT: ParsedLUT?` is passed down from `DeviceFolderView` → `FolderContentView` → `MediaGridView` → `VideoFullScreenView` as a normal parameter (prop drilling). This is intentional: avoids coupling navigation state to the ViewModel.
- LUT parsing is done in `Task { await Task.detached { LUTStore.parseCube(at:) }.value }` to keep heavy work off the main thread while safely updating `@State` on the main actor.

### LUT Grade on NAS destinations (v2.2.0)

The NAS Browse path (`NASBrowserView`) has full LUT Grade parity with the local `DeviceFolderView`. Key facts:

- **Two separate Browse paths.** Local SSD folders route through `DeviceFolderView`; NAS folders route through `NASBrowserRootView` → `NASBrowserView` (a generic SMB file lister). The LUT Grade section had to be added to `NASBrowserView` explicitly — it is not shared code. Anything added to the local LUT flow must be mirrored there.
- **LUT assignment is keyed by a plain `String`, not a `URL`.** `BackupBrowserViewModel` exposes key-based `assignedLUTName(forKey:)` / `assignLUT(named:forKey:)` / `removeLUT(forKey:)`; the old URL-based methods are thin wrappers using `deviceFolder.lastPathComponent`. NAS folders use `BackupBrowserViewModel.nasLUTKey(subPath:)` = `"nas:" + subPath` so a NAS folder never collides with a local device-folder name in the shared `lutAssignments` UserDefaults dict.
- **`LUTPickerSheet` and `VideoFullScreenView` are now `internal` (not `private`)** and reused by `NASBrowserView`. `LUTPickerSheet` takes a `folderKey: String` (not a `URL`).
- **NAS LUT Grade section shows only when `!subPath.isEmpty` and the folder name doesn't end in `" (Graded)"`** — i.e. at device-folder level, matching local. Not at the NAS root.
- **Grading is per-video, never "grade all".** A camera folder mixes LOG and non-LOG footage; grading non-LOG with a LOG LUT ruins it. `NASBrowserView` has a multi-select mode (Select / Select All / Grade), mirroring `MediaGridView`. `startNASGrading(target:subPath:relFiles:lut:)` takes the explicit list of chosen files.
- **Download → grade → upload.** `VideoGradingEngine.grade(source:destination:lut:)` is now `internal` and reused: each NAS clip is downloaded (`SMBTarget.download`) to a temp file, graded locally, then uploaded (`SMBTarget.upload`) to the `(Graded)` sibling (`nasGradedBase(forSubPath:)`). Skip check uses `SMBTarget.existingSize(forRelative:)`. NAS grading state is separate: `nasGradingState` / `nasGradingSubPath`; cancelled in `stopAccess()`.
- **Bandwidth caveat:** unlike local grading (direct filesystem), NAS grading transfers each clip twice over the network (down + up). Slow for 4K, heavy on cellular. Not yet gated behind a mobile-data warning.
- **Fix (both paths):** `VideoGradingEngine.run`'s catch now deletes a failed export's partial file, so it isn't later mistaken for "already graded" via `fileExists`.
