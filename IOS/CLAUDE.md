# PhotoVideoBackup — iOS

All paths in these notes are relative to the repository root. Transverse rules (versions and parity, languages, documentation): `../CLAUDE.md`.

**Index — read only when the task needs it:** `IOS/docs/Backup-profiles.md` (profiles, 2.7.0) · `IOS/docs/Regression-tests.md` (regression test system, NAS/remote test recipes) · `IOS/docs/Low-space-and-iCloud.md` (streamed export with little free space, iCloud eviction, destination independence) · `IOS/docs/LUT-Grade.md` (Browse LUT Grade, local and NAS) · `IOS/docs/DiagnosticLog.md` (crash tracing). Engine rules: `Documentation/Engine-principles.md`.

### LanguageManager — critical localization rules

The app uses a custom `LanguageManager` that swizzles `Bundle.main` with `LanguageBundle` to intercept `localizedString(forKey:value:table:)`. This works for most cases but has **known limitations**:

**`String(localized: key, locale: someLocale)` does NOT reliably bypass `LanguageBundle`** — the `locale:` parameter is often ignored; the result depends on `LanguageManager.selectedCode`, not the locale passed. Do not rely on `locale:` to force a specific language in `String(localized:)`.

**The only reliable way to respect the selected language in a View** is `Text(LocalizedStringKey)` — SwiftUI's `Text` uses `.environment(\.locale, languageManager.currentLocale)` (set at the root in `PhotoVideoBackupApp`) and bypasses the `LanguageBundle` issue entirely.

**Rules for localized strings in Views:**
- Prefer `Text("key")` (LocalizedStringKey literal) over `String(localized: "key")` wherever possible.
- When a view component takes a `String` parameter (e.g. a custom struct with `name: String`), change the parameter to `LocalizedStringKey` or use a `@ViewBuilder` content closure so the `Text` stays as `LocalizedStringKey`.
- For verbatim (user-provided) strings, use `Text(verbatim: value)` to prevent SwiftUI from treating them as localization keys.
- `String(localized:)` without `locale:` is fine in ViewModels and non-View contexts where `LanguageBundle` intercepts correctly.

**Date formatting:** `Date.formatted()` uses `Locale.current` (device language), not the app language. Always pass `.locale(languageManager.currentLocale)` explicitly: `date.formatted(Date.FormatStyle(...).locale(languageManager.currentLocale))`.

**Byte count formatting:** `ByteCountFormatter.string(fromByteCount:countStyle:)` uses `Locale.current`. Use `Int64.formatted(.byteCount(style: .file).locale(languageManager.currentLocale))` instead.

**Never bind a locale-formatted numeric `TextField` directly to `@AppStorage`.** `TextField(value: $storedInt, format: .number)` reads the **environment locale** for both formatting and parsing. Because the root injects `.environment(\.locale, languageManager.currentLocale)` and that locale **follows the system language** in "System Default" mode, a system-language change re-renders and re-parses the field, which can write a spurious value into the store (field observed: an "Unlimited" limit turning into `6` after a language switch). A non-optional `Int` also can't represent an empty/"unlimited" state — `0` formats to `"0"` and hides the placeholder. **Fix pattern** (see the "Max files per session" field in `SettingsView`): edit through a `@State private var` **String** buffer, initialise it in the view's load/onAppear (`0 → ""` so the placeholder shows), and commit explicitly (on focus loss / a keyboard **Done** button / `onDisappear`) via a **pure, locale-independent** parser that keeps digits only (`SettingsView.normalizedFileLimit(from:)` — empty/zero/non-numeric ⇒ 0). Unit-tested by `FileLimitFieldTests` (grouping separators like `"1,000"` / `"1 000"` / `"1.000"` must all parse to `1000`).

**`FolderOrganization.labelKey`** returns a `LocalizedStringKey` for use in SwiftUI `Text`. Use this in Pickers and views instead of `displayName` (which uses `String(localized:)`).

The app language follows the iPhone system language by default. Users can override it in Settings → Language (in-app picker powered by `LanguageManager`).

## Codebase
- iOS app written in Swift / SwiftUI
- Minimum target: iOS 16 (USB-C iPhones, iPhone 15+)
- Architecture: `@Observable` view models, no Combine
- IAP via StoreKit 2 (`StoreManager`)
- Destination bookmarks persisted via `DestinationManager`

## Mac "Designed for iPad" support

The app runs on Apple Silicon Macs via the "Designed for iPad" mode (no Mac Catalyst). Key constraints and workarounds implemented:

**Folder picker**
- `UIDocumentPickerViewController` fails silently on Mac — it uses an XPC remote view service (`ViewBridge`) that is non-functional in this mode.
- `fileImporter` SwiftUI modifier also uses `UIDocumentPickerViewController` internally on iOS/Mac and exhibits the same failure.
- **Fix**: `MacOpenPanel` (`Modules/MacOpenPanel.swift`) accesses `NSOpenPanel` via the Objective-C runtime. `runModal` returns `NSInteger` (not an object) — `perform(_:)` returns nil for non-object returns, so the IMP is called via `class_getMethodImplementation` + `unsafeBitCast`.
- All folder picker entry points check `ProcessInfo.processInfo.isiOSAppOnMac` and branch to `MacOpenPanel.pickFolder()` on Mac.

**Security-scoped bookmarks on Mac**
- Bookmarks must be created with `URL.BookmarkCreationOptions(rawValue: 2048)` (`.withSecurityScope`) and resolved with `URL.BookmarkResolutionOptions(rawValue: 1024)` (`.withSecurityScope`) — these are macOS-only raw values used at runtime since the iOS SDK doesn't expose them as named constants.
- `DestinationManager.saveBookmark` and `resolveBookmark` apply these conditionally via `isiOSAppOnMac`.
- `bookmarkData(options: .minimalBookmark)` fails with "kCFURLBookmarkCreationMinimalBookmarkMask cannot be used with scoped bookmarks" when `startAccessingSecurityScopedResource()` returns true. Use `options: []` (or the `.withSecurityScope` raw value on Mac).
- After reconfiguring a destination (first launch on Mac), the user must tap Choose… once to create a properly scoped bookmark — existing iOS bookmarks do not carry Mac security scope data.

**Entitlements**
- `com.apple.security.files.user-selected.read-write` added to `PhotoVideoBackup.entitlements`.
- `CODE_SIGN_ALLOW_ENTITLEMENTS_MODIFICATION = YES` in both Debug and Release build configurations.

**User use case**
- iPhone for lightweight travel (flights), Mac for road trips where multiple sources (DJI Neo 2, SD cards) are backed up to a portable SSD with full reporting.

## Known iOS API constraints
- `URLResourceValues.volumeURL` does not exist on iOS — use the NSURL bridge: `(url as NSURL).getResourceValue(&value, forKey: .volumeURLKey)`. Note: this method is `throws` in Swift, returns `Void`, not `Bool` — use `try?` and check the out-parameter separately.
- SourceKit false positives are common throughout this project (e.g. "Cannot find type 'PHMediaItem'", "'UIViewControllerRepresentable'", "'UIDocumentPickerViewController'"). They appear on nearly every file edit and do not reflect real compilation errors. Ignore them — the project builds correctly in Xcode.

## DestinationManager — companion UserDefaults keys
Each bookmark key (e.g. `PhotoVideoBackup.bookmark.ssd1`) has two companion entries saved at `saveBookmark` time:
- `<key>.displayName` — volume localized name (used for offline display when disk is disconnected)
- `<key>.folderPath` — folder path relative to volume root, e.g. `X/Y` (computed via `volumeURLKey` NSURL bridge)
Both must be cleared in `clearBookmark`. This pattern allows destinations to remain visible (grayed) when the drive is unplugged.

## Device support — file types & folder structures
- **DJI Mini 3 Pro**: DCIM folders prefixed `DJI_` → `mp4`, `jpg`, `jpeg`, `dng` + `.srt` telemetry
- **DJI 360 / Action** (`DeviceType.dji360`): DCIM folders matching `^\d{3}` (e.g. `100DJIMED`, `100MEDIA`) → `mp4`, `mov`, `jpg`, `jpeg`, `dng`, `mp3`, `osv` + `.srt`
- **Insta360 X5**: DCIM, `.insv` / `.insp` / `.lrv`
- **GoPro HERO**: DCIM folders matching `100GOPRO` → `mp4`, `jpg`; skips `.lrv` (proxy) and `.thm` (thumbnail)
- **Generic**: `mp4`, `mov`, `avi`, `jpg`, `jpeg`, `heic`, `png`, `dng`, `raw`, `cr2`, `cr3`, `arw`, `nef`, `rw2`, `insv`, `insp`, `braw`, `mp3`

## Background execution
- `UIApplication.shared.isIdleTimerDisabled = true` while backup runs — prevents auto screen lock.
- `UIApplication.shared.beginBackgroundTask` gives ~30 s of continued execution if user backgrounds the app.
- Both are managed in `DashboardViewModel.beginBackgroundExecution()` / `endBackgroundExecution()`, called at start/end of every backup (including all early-return error paths).

## UIDocumentPickerViewController
- Set `picker.directoryURL` to open the picker at a specific location (iOS 13+).
- The picker itself allows creating folders via the "…" menu — no need to implement folder creation in-app.
- `FolderPickerView` takes an `initialDirectory: URL?` parameter; pass `nil` for default behaviour.

## External source bookmarks — iOS security-scoped bookmark constraints

This area is tricky. Key facts learned from debugging:

**Create the bookmark immediately in the picker callback.**
The security-scoped URL provided by `UIDocumentPickerViewController` must have its bookmark data created synchronously inside the `onPick` closure (while `startAccessingSecurityScopedResource()` is still valid). If the URL is stored in `@State` and the bookmark is created later (e.g. after an alert interaction), the security scope may have expired and `bookmarkData()` will produce a bookmark that cannot be resolved on the next app launch. This is why `DashboardView`'s picker callback creates the bookmark immediately and stores `Data`, not `URL`, in `pendingSourceData`.

**Use `options: []`, not `.minimalBookmark`.**
`.minimalBookmark` stores only a path string. For external volumes (SD cards via USB-C reader) whose mount point can change between connections, this is insufficient — the bookmark resolves only while the card remains at the exact same path. `options: []` stores volume UUID, inode, and sandbox extension data, making it resolvable even if the card remounts at a different path.

**Bookmark resolution can fail transiently at app launch (timing).**
iOS may not have fully mounted the external volume by the time `onAppear` fires. `loadPersistedSources()` loads the source as offline (rootURL = nil), then a delayed `retryOfflineSources()` (800 ms later) re-attempts resolution. The same retry runs on every `refreshDestinationStatuses()` call (toolbar Refresh button) and on `UIApplication.willEnterForegroundNotification`.

**Eject + reinsert invalidates the bookmark (iOS security model).**
iOS security-scoped bookmarks for external volumes embed a sandbox extension tied to the specific mount instance. When a card is ejected and reinserted, iOS creates a new mount instance; the old extension is invalid and `URL(resolvingBookmarkData:)` throws. The automatic retry cannot fix this — it requires the user to tap **Reconnect**, which re-opens the folder picker and creates a fresh bookmark for the new mount instance. `DashboardViewModel.reconnectSource(id:url:bookmarkData:)` updates the existing source entry in-place (preserving name and device type) and replaces only the bookmark data in UserDefaults.

**`ExternalSource.rootURL` is `URL?` (nil = offline).**
Sources with a failed bookmark are kept in `externalSources` with `rootURL = nil` and `isAvailable = false`. They display as grayed ("Not connected") so the user knows the source exists but is unreachable. `startBackup(from:)` guards against nil rootURL with an explicit error message.

## Backup progress — ETA
- `DashboardViewModel` tracks `backupStartDate: Date?` and exposes `estimatedSecondsRemaining: Double?`.
- ETA is computed from elapsed time and `overallProgress` (elapsed / progress × (1 − progress)), displayed after 5 s with >1 % progress.
- `resetSpeedTracking()` is called at backup start and `finishSession`. `updateSpeedEstimate(_:)` is called inside every `for await progress in stream` loop.

## Local notifications
- `UNUserNotificationCenter` permission is requested once at launch via `DashboardViewModel.requestNotificationPermission()`, called from `PhotoVideoBackupApp.onAppear`.
- `NotificationDisplayDelegate` (in `PhotoVideoBackupApp.swift`) implements `UNUserNotificationCenterDelegate` and returns `.banner + .sound` so notifications appear even when the app is in the foreground.
- A notification is sent at the end of every backup inside `finishSession()` via `sendCompletionNotification(_:)`.

## FolderOrganization — backup folder structure

`Modules/FolderOrganization.swift` centralises all folder-structure logic.

```swift
enum FolderOrganization: String, CaseIterable {
    case flat        // {destination}/{deviceName}/{filename}
    case byMonth     // {destination}/{deviceName}/{yyyy-MM}/{filename}
    case byDate      // {destination}/{deviceName}/{yyyy-MM-dd}/{filename}  ← default
    case byYearMonth // {destination}/{deviceName}/{yyyy}/{MM}/{filename}
}
```

- UserDefaults key: `"folderOrganization"` (String, rawValue of the enum)
- Default: `byDate`
- `FolderOrganization.current` reads UserDefaults synchronously; safe to call from actor context (both engines call it).
- Both `PHBackupEngine` and `FileCopyEngine` delegate destination URL construction to `FolderOrganization.current.destinationURL(root:deviceName:date:fileName:)`.
- `BackupSession` stores the value at backup time in `folderOrganizationRaw: String` (default `"byDate"`) so History / Report can display which mode was used.

## MediaScanner — capture date priority

The capture date is resolved by `MediaScanner.resolveCaptureDate(at:)` with this priority:
1. **EXIF `DateTimeOriginal`** via ImageIO (`exifCaptureDate`) — images only (JPG, DNG, etc.)
2. **Video container `creationDate`** via AVFoundation (`videoCreationDate`) — MP4, MOV, AVI, M4V, INSV, BRAW. Reads `AVMetadataCommonKeyCreationDate` from `AVURLAsset.commonMetadata`. This date is embedded by the camera/drone in the QuickTime/MP4 container and **survives any file copy**, regardless of filesystem timestamps.
3. **`contentModificationDate`** (filesystem) — fallback of last resort.

The video container date (step 2) is critical for the two-step iOS relay workflow (see below): without it, `modificationDate` is used for videos, which changes at each copy and produces duplicate destination folders.

### Deferred resolution (v2.5.0+)

`resolveCaptureDate` is **`nonisolated static`** and its metadata reads (ImageIO / `AVURLAsset`) are the **expensive** part of a scan — per file, tens of seconds on a large set. The scan therefore **no longer computes it**: `MediaScanner.mediaFile(at:)` returns `captureDate: nil` and reads only the cheap `fileSize` / `modificationDate` (`stat`), so a scan is a fast enumeration and the **first file starts almost immediately**. `FileCopyEngine` resolves the date **once per file at the top of its copy loop** — before the destination path is built (folder-by-date needs it) and before the physical-existence check — and threads that value into `record(...)` (new `captureDate:` parameter) so the IndexedFile still stores the real capture date. Same total work as before, moved into the loop where each file already reports progress; the value is identical, so folders and dedup do not change. One visible consequence: `MediaScanner`'s end-of-scan sort now orders by `modificationDate` (via `sortDate`'s fallback, since `captureDate` is nil at scan time) instead of capture date — a cosmetic change to copy order only. Covered by `DeviceScannerTests` (the resolver's nil contract, plus every existing `…/2024-01-14/…` assertion which depends on the modification-date fallback). **`PHBackupEngine` is unchanged** — a `PHAsset`'s date is `asset.creationDate` (already cheap); the Photos scan's real cost is `PHAssetResource.assetResources(for:)` per asset, a separate deferral not yet done.

## Fail-fast preconditions

`DashboardViewModel.startBackup()` (Photos) validates the **device name** (a synchronous `UserDefaults` read) **before** `beginRun`/the scan, not after — a missing name now fails instantly instead of costing a full library scan first. Disk-space still runs after the scan because it needs the file sizes.

## FileCopyEngine — modification date preservation

`streamCopy` propagates the source file's `modificationDate` to all destination files after the copy via `FileManager.setAttributes([.modificationDate: srcDate], ...)`. This ensures the filesystem date survives the relay chain (Neo 2 → SD → SSD) even if the container metadata is not available for a given format.

## iOS two-step relay backup (DJI Neo 2)

iOS has one USB-C port — source and destination cannot both be connected simultaneously. Workaround:

- **Step 1**: Connect Neo 2 → backup to SD card (SD card is the destination).
- **Step 2**: Connect SD card as *source* → backup to SSD (SSD is the destination).

For step 2 to deduplicate correctly against files already on the SSD (e.g. from a prior Mac direct backup), the source `displayName` used as the device folder **must match** step 1's source name. The simplest way: when adding the SD card source in step 2, navigate inside it and select the device subfolder directly (e.g. `DJI Neo 2/`) — its `lastPathComponent` becomes the `displayName` automatically.

The date fixes above (container date + modification date preservation) ensure that `SSD/DJI Neo 2/2024-01-14/file.mp4` from a direct Mac backup and from the two-step relay produce the **same path**, so deduplication via physical file existence check works correctly.

## Naming profile — rename applied as the file is first written

`NamingProfile` (`Modules/RenameEngine/RenamePattern.swift`), Settings → Backup → **File naming** (`NamingProfileView` in `SettingsView.swift`). UserDefaults keys `namingProfileEnabled` (Bool, default false) and `namingProfilePattern` (default `{YYYY}-{MM}-{DD} {hh}H{mm}M{ss} {device}`), read synchronously like `FolderOrganization.current`. Tokens: `{YYYY} {MM} {DD} {hh} {mm} {ss}` (capture date, local time), `{device}` (device folder name **without whitespace**), `{original}` (source name without extension). **No `{index}`** (a counter is not reproducible between runs; it is stripped if present). The extension is kept as-is. Profile off, blank, or an empty result ⇒ the source name is kept. `/` and `:` are replaced by `-`. The **old manual batch rename (Browse tab: `RenameSheet`, "Rename (N)" button, `IndexStore.updateDestinationPath` / `captureDate(forDestinationPath:)`) was removed** — renaming is implicit. Only files copied after the profile is switched on are named by it; existing files keep their names. Tested by `DeduplicationEdgeCaseTests` (`test_namingProfile_*`, incl. adoption of existing files).

`IndexStore` methods for deduplication:
- `sourceHashes(writtenAt:) -> [String]` — the **ledger**: SHA-256s of the sources recorded as written at a destination path (looked up by `fileName` = destination name). Empty = unknown to the index. Consumed by `resolveCoverage`.

## Backup engine architecture — memory & batching

Both `PHBackupEngine` and `FileCopyEngine` use the same pattern to avoid memory pressure on large libraries:

- **No `session.files.append`** — IndexedFile objects are inserted directly into the SwiftData context (`IndexStore.shared.context.insert(indexed)`). SwiftData manages the relationship via its inverse; never fault in the full `session.files` collection during a backup run.
- **Batch save every 500 files**: `if index > 0 && index % Self.batchFlushInterval == 0 { await MainActor.run { IndexStore.shared.save() }; try? await Task.sleep(nanoseconds: 10_000_000) }` — the 10ms sleep gives iOS room to reclaim memory between batches.
- **Stats via actor-isolated counters**: `_copiedCount`, `_skippedCount`, `_failedCount`, `_totalBytesCopied`, `_wasLimited`, `_disconnectedCount` are actor-isolated vars on the engine. They are read after the stream completes via `engineResult: EngineResult`. `finishSession` uses these counters directly — it never scans `session.files`.

## Disk-space preflight

`DiskSpacePreflight.check(largestFileBytes:destinations:usesStagingCopy:)` refuses a backup that cannot fit before it starts, rather than letting it die mid-file with a partial session.

- Sized on the **smallest single file**, not the total and **not the largest**. A file too big to fit fails on its own and the run continues with the rest, so one oversized video must not block the two hundred small ones behind it. This check catches only the case where *nothing* can proceed. Sizing it on the largest file was the original mistake.
- The NAS-only staging branch additionally checks **per file** before `exportToTemp`, so an oversized file is reported as "Not enough free space on this device to copy this file." and skipped, rather than costing a full read and returning an opaque POSIX error.
- `exportToTemp` deletes its partial file when the export throws. The caller's `defer` is only registered once the function has returned a URL, so without this a failed 4 GB export leaked its partial file — making a disk-full run progressively worse with every retry.
- Counted copies: the staging copy (only when **every** target is remote — a NAS-only session, the one case that still stages) plus any destination on the **device volume** — i.e. an iCloud Drive folder. External SSDs are a different volume; SMB targets stream from staging. Volume identity is compared via `.volumeIdentifierKey` against `temporaryDirectory`.
- Uses `volumeAvailableCapacityForImportantUsage` (includes purgeable space iOS reclaims), not raw free bytes.
- **Fails open.** `availableBytes` is `Int64?`; nil means the volume could not be read and the backup proceeds. Returning 0 instead would have refused *every* backup.
- A file size of 0 (iCloud assets before download) enforces only the safety margin.
- Refusals are logged as `[DISKSPACE] refused required=… available=… largest=… deviceCopies=…`.

## Mid-backup disconnection detection (v2.1.4+)

`streamCopy` in both engines handles per-destination disconnection:

- Destinations are tracked as `(handle: FileHandle, dest: URL)` pairs.
- On `handle.write()` failure: `isVolumeReachable(dest)` checks `volumeTotalCapacityKey` on the destination folder. If 0 or throws → volume gone → drop this destination, continue with others.
- If all destinations disconnect → throw `CopyError.allDestinationsDisconnected` → main loop catches it, breaks, marks session `.partial` or `.failed`.
- `StreamResult` carries `disconnected: [URL]` and `written: [URL]` — verify and modificationDate propagation only apply to `written` destinations.
- `_disconnectedCount` accumulates across files; `finishSession` sets `.partial` if `disconnectedCount > 0`.
- `[DISC_ERROR]` tag written to DiagnosticLog on every disconnection event.

**Security scope for multiple SSDs**: `startAccessingSecurityScopedResource()` can return `false` on iOS for a valid external volume (sandbox extension already embedded in the bookmark). **Never filter destinations on this return value** — call it on all destinations for side effects, keep all in `accessed`. Actual inaccessibility is caught by the copy engine at write time.

## Report — multi-destination display (v2.1.4+)

When `session.destinations.count > 1`, `ReportView` switches to a multi-target layout:

- **Summary**: one `TargetSummary` block per SSD showing Copied / Skipped / Failed counts for that SSD specifically. Computed by `targetSummaries()` — iterates `session.files`, checks `file.destinationPaths.contains { $0.hasPrefix(root) }` per destination root.
- **Files detail**: single `ReportMultiTargetFilesView` (replaces 3 separate Copied/Skipped/Failed lists). Each file row shows filename + per-SSD status indicator (● green = copied, ● orange = skipped, ● red = failed/disconnected) + size + date.
- Per-target status derived from `file.destinationPaths` vs `session.destinations` — no new SwiftData fields needed.
- Single-destination sessions keep the existing Copied / Skipped / Failed split navigation.

## Backup session — file limit and partial status

- UserDefaults key: `"backupFileLimit"` (Int, 0 = unlimited)
- Setting exposed in Settings → Backup as "Max files per session".
- The limit applies only to files that actually need copying (files already at the destination are skipped and do not count against the limit).
- When the limit is reached, the engine sets `_wasLimited = true` and breaks. `finishSession` sets `session.status = .partial`.
- `SessionStatus.partial` is displayed as orange in History (`exclamationmark.arrow.circlepath`), Report (header badge + warning label), DashboardView completion banner, and push notification.

## BackupSession — fields added across versions

All fields use SwiftData default values (lightweight migration — no migration plan needed):
- `sourceDisplayName: String = ""` *(v1.4.0)* — human-readable source name saved at backup time. Used in History/Report so the source is readable even after removal.
- `folderOrganizationRaw: String = "byDate"` *(v1.4.0)* — rawValue of `FolderOrganization` at backup time. Used in History/Report to display which folder structure was used.
- `destinationDisplayNames: [String] = []` *(v1.7.0)* — display names of destination drives at backup time (e.g. `["SanDisk / Backup"]`). Shown in History rows and Report summary. Old sessions fall back to path last component.

## Browse tab — BackupBrowser module
- `BackupBrowserViewModel` (`Modules/BackupBrowser/`) manages security-scoped access to SSD destinations: call `startAccess()` on tab appear, `stopAccess()` on disappear. Thumbnails are cached in memory for the session.
- Navigation hierarchy: `BackupBrowserView` → `DeviceFolderView` (LUT Grade section + subfolders) → `FolderContentView` (recursive) → `MediaGridView`.
- `DeviceFolderView` is the first level after tapping a device folder. It shows the LUT Grade section at the top, then subfolders and/or a root files link.
- `FolderContentView` is recursive — it handles any depth of subfolder (date folders, year/month folders, etc.) and falls through to `MediaGridView` when no subfolders exist.
- Videos play via `VideoFullScreenView` (full-screen `AVPlayerViewControllerRepresentable` + dismiss button). If an `activeLUT` is set, a `AVMutableVideoComposition(asset:applyingCIFiltersWithHandler:)` is attached to the `AVPlayerItem` for real-time LUT preview.
- Thumbnail generation: ImageIO (`CGImageSourceCreateThumbnailAtIndex`) for images, `AVAssetImageGenerator` for videos.
- Full-size image in `MediaDetailView` is loaded via ImageIO capped at 2048 px to avoid memory pressure on large RAW files.

## Browse tab — multi-select and share
- Selection mode is local state in `MediaGridView` (`@State selectionMode`, `selectedURLs: Set<URL>`).
- Toolbar in selection mode: **Cancel**, **Select All / Deselect All**, **Grade**, **Share (N)**.
- On share: selected files are copied to a unique temp directory (`FileManager.default.temporaryDirectory/pvb_share_{UUID}/`) in a detached task, then presented via `UIActivityViewController` (`ActivityShareSheet`).
- Temp directory is deleted in the `onDismiss` handler of the sheet (via `cleanupTempFiles()`).
- Security-scoped access opened in `BackupBrowserView.onAppear` remains valid throughout the entire navigation stack — no need to re-open per operation.
- `BackupBrowserViewModel.refreshFolder(_:)` increments `folderListVersion` to force re-enumeration (after grading).

## File reading — InputStream, not FileHandle.readData

**Never use `FileHandle.readData(ofLength:)` for reading source or destination files.** This old ObjC API raises an `NSException` (not a Swift `Error`) on I/O errors — exceptions are uncatchable in Swift and crash the app silently.

**Always use `InputStream`:**

```swift
guard let stream = InputStream(url: url) else { throw ... }
stream.open()
defer { stream.close() }
var buffer = [UInt8](repeating: 0, count: chunkSize)
while stream.hasBytesAvailable {
    let n = stream.read(&buffer, maxLength: chunkSize)
    if n < 0 { throw stream.streamError ?? ... }
    guard n > 0 else { break }
    // use Data(buffer[0..<n])
}
```

`stream.read(_:maxLength:)` returns `Int`: `-1` = error (check `stream.streamError`), `0` = EOF, `>0` = bytes read. Always catchable, no ObjC exceptions.

`FileHandle` is still used for **writing** (`handle.write(contentsOf:)` throws Swift errors correctly).

## IndexStore — SwiftData corruption recovery

`IndexStore.init()` no longer calls `fatalError`. Recovery sequence:
1. Normal `ModelContainer` init → success → proceed.
2. Failure → delete `.store`, `.store-shm`, `.store-wal` from Application Support → retry → `didResetHistory = true`.
3. Still failing → in-memory container → app works, history not persisted → `didResetHistory = true`.

`DashboardViewModel.onAppear()` checks `IndexStore.shared.didResetHistory` and surfaces a user-visible message. **Never add `fatalError` back** — a corrupted database should not prevent the app from launching.

## AppConstants

`App/AppConstants.swift` centralises app-wide constants:
```swift
enum AppConstants {
    static let supportEmail = "photovideobackup@icloud.com"
}
```

Use `AppConstants.supportEmail` everywhere an email address is needed (Settings Support section, DiagnosticLogView). Never hardcode the address inline.

## WebDAV destination (2.8.0 — in development, not released)

Specs: `Documentation/WebDAV-2.8.0.md` (validated on a Docker Nextcloud and a real pCloud WebDAV account), `Documentation/PCloud-2.8.0.md` (API route, waiting for pCloud to approve an app). `Modules/CopyEngine/WebDAVTarget.swift`: `WebDAVTarget` (a `RemoteBackupTarget` over `URLSession`), `WebDAVConfig` (profile field `BackupProfile.webdav`, password in the Keychain under `profile.<uuid>.webdav`), `WebDAVMultiStatus` (PROPFIND parser), `WebDAVTrust` (certificate pinning + the session delegate). `ProfileDestination.webdav`, templates `photosToWebDAV` / `cameraToWebDAV`, `ProfileWebDAVEditor`, `WebDAVBrowserView`; Pro, like the NAS.

- **Never overwrite**: `PUT` with `If-None-Match: *` (412 → `WebDAVError.alreadyExists`); the engine's name-chain check before the copy is what protects servers that ignore it. Verification = full re-download SHA-256, like SMB. Offline ≠ empty: an unreachable server never prunes the ledger.
- **Folders are asked with a trailing slash** (`MKCOL`, listing): Apache-based servers (pCloud) answer 301 otherwise, and **URLSession drops the Authorization header on a redirect** — it surfaced as "wrong credentials". `WebDAVTrust.Delegate` follows same-host redirects with the original method/headers/body. Do not remove it.
- **Nextcloud chunked upload** (`chunkedUpload`): capability read from `/ocs/v1.php/cloud/capabilities` (`dav.chunking == "1.0"`), above 100 MB in 10 MB chunks to `remote.php/dav/uploads/<user>/<id>` then `MOVE .file` with `Overwrite: F` and `OC-Total-Length`; deterministic upload id (destination + size + date) resumes an interrupted upload; the upload folder is deleted on any failure. Not done: cleanup of stale upload folders at the next run.
- **Self-signed certificates**: *Test connection* maps TLS errors to `.untrustedCertificate`; the editor reads the presented certificate (`WebDAVTrust.presentedFingerprint`, challenge cancelled, nothing sent), shows its SHA-256 and stores it as `WebDAVConfig.pinnedCertificate`; afterwards **only that exact certificate** is accepted (`.certificateChanged` otherwise). No trust-everything mode; https only.
- **Tests**: `WebDAVTargetTests` (in-process fake server `FakeWebDAVServer`: PROPFIND/MKCOL/PUT/GET/DELETE/MOVE, 401/412/413/offline/redirect/chunk switches) and `ProfileTests`; `make test-webdav` runs `LiveWebDAVIntegrationTests` against a real server described by `webdav-test-config.json` (gitignored, simulator; `"selfSigned": true` for the pinning test; **delete the file afterwards, it holds a password**). `make test-all` excludes it. A throwaway Nextcloud: Docker `nextcloud:apache` + an nginx TLS proxy with a self-signed certificate.
- **Not done**: LUT Grade on WebDAV, plain http on private addresses, Android, Synology/Hetzner/ownCloud validation. A profile with a WebDAV destination cannot be decoded by older builds (kept aside by the tolerant read, not lost).
- **Screenshots to retake at the 2.8 bump** (the simulator blocked on a system "Apple account validation" prompt, so they were not captured): `backups_new` (now: choose what to back up) and `backups_create` (now: the editor with Destinations and the server forms), plus a screenshot of the server type list and of the WebDAV certificate step.
- The guide (13 languages) and the privacy policy already describe it; **do not push `main` before the release** (the root guide would document a feature the store app lacks) and at release bump `version_line`, then `build_site.py --snapshot 2.8 --freeze`.


## Languages: 12 (2.7.0) — iOS part

- **iOS**: `Localizable.xcstrings` / `InfoPlist.xcstrings` hold `ja ko hi ar` for every key the code uses (355 keys; a key with no translation falls back to English). `LanguageManager.availableLanguages` and the Settings picker list the four (native names 日本語, 한국어, हिन्दी, العربية), `knownRegions` in `project.pbxproj` has them. **Arabic is right-to-left**: SwiftUI derives `layoutDirection` from the system language, not from `\.locale`, so `PhotoVideoBackupApp` sets `.environment(\.layoutDirection, languageManager.layoutDirection)` (computed in `LanguageManager` from the selected/preferred language). Checked in the simulator in `ar` (tabs, cards and arrows mirrored), `ja`, `hi`.

## pCloud API destination — built, hidden (2026-11-19)

`PCloudTarget` / `PCloudAuth` / `ProfilePCloudEditor` / `ServerConnection.pcloud` exist, are tested (`PCloudTargetTests`, live `make test-pcloud` with the gitignored `pcloud-config.json`) and validated on a real EU account, but the destination is **not offered in 2.8.0**: `ServerKind.selectable` filters it out of the *Add a destination* menu. Why: the pCloud app is an application-folder app — the token's root is `/Applications` and files land in `/Applications/PhotoVideoBackup`, not where the WebDAV route writes; deleting that folder makes every call fail with 2002 until the user signs in again (reported as `PCloudError.appFolderMissing`); a user coming from WebDAV re-copies everything; Android has no equivalent (version parity). pCloud stays a WebDAV preset in the guide. Redirect URI registered at pCloud: `https://gduval78.github.io/PhotoVideoBackup/pcloud-callback.html` (custom scheme refused; the relay page `pcloud-callback.html` at the repo root hands the fragment to `photovideobackup://pcloud`). Details and how to reopen it: `Documentation/PCloud-2.8.0.md`.

## Limited photo access (2.7.1 feedback)
`PHPhotoLibrary` `.limited` is accepted by `PHLibraryScanner` but sees only the selected photos: `GalleryAccess.isLimited` drives the warning card in `BackupsView` (re-checked in `refreshConnections`, i.e. on appear and on foreground), the extra `CompletionBanner` line and `[GALLERY_ACCESS] limited` in the log. An app cannot upgrade limited access: the button opens Settings. The banner's "Saved to:" labels are `currentDestinationNames` captured at the start of `finishSession` (it clears them).
