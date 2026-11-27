# Closed-test feedback on Android 2.7.1 — changes for iOS and Android

Source: TestCircle n° 128 summary (`DEV/TestsAndroid/Documentation/services/synthese-retours-photovideobackup-2026-11-27.md`).
Decided by Gérard on 2026-11-27: the 4 points below, on **both platforms** (same English strings, same behaviour).
Shipped with the next release (no lone patch), except point 1 which may justify a quick fix.
The "system buttons overlap" feedback was already fixed by commit 88f801d (Android).

## 1. Limited photo access is silent (reliability)
Android 14+ ("Select photos") and iOS ("Limited access") let the user grant only some photos. Today both apps treat
that as full access (`Gallery.canRead()` Android, `PHLibraryScanner.scan()` iOS) and back up only the selected
photos without saying so — the likely cause of "only three files backed up".

- Detect it: iOS `PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited`; Android SDK ≥ 34 with
  `READ_MEDIA_VISUAL_USER_SELECTED` granted and `READ_MEDIA_IMAGES` not granted. Android: declare
  `READ_MEDIA_VISUAL_USER_SELECTED` in the manifest and request it with the other media permissions (Android 14
  recommendation; without it the system uses a session-only compatibility grant).
- Main backups screen (Dashboard iOS / Backups Android): when at least one backup uses the phone's photo library
  and access is limited, show a warning card:
  - title **"Limited photo access"**
  - text **"PhotoVideoBackup can see only the photos you selected, so only those will be backed up."**
  - button **"Allow full access"** — iOS opens `UIApplication.openSettingsURLString` (an app cannot upgrade
    limited access itself); Android re-requests the media permissions, and opens the app's system settings when
    the dialog can no longer be shown.
  - Re-check on return to the foreground (scenePhase active / ON_RESUME); the card disappears once access is full.
- Completion banner of a photo-library backup run under limited access: an extra line
  **"Only the photos you selected were backed up (limited access)."**
- Diagnostic log: `[GALLERY_ACCESS] limited` at scan time.
- Denied access: unchanged.

## 2. The end-of-backup summary does not say where the files went
Completion banner (iOS `CompletionBanner` / `CompletionBannerSection`; Android `Banner` / `BannerCard`): add a line
**"Saved to: %@"** (Android `%1$s`) with the destination labels joined by ", ", using the short labels already
shown for destinations elsewhere in the app (drive / folder, NAS name, WebDAV server…). Captured when the
session starts. No "Open" button (not reliable on either platform).

## 3. No privacy policy in the app
Settings → About, right below "Documentation": a row **"Privacy Policy"** opening
`https://gduval78.github.io/PhotoVideoBackup/privacy-policy.html` (the root page redirects on the browser language).
Constant next to the documentation URL (`AppConstants`). No terms of use: none is published (App Store uses
Apple's standard EULA).

## 4. The value of the app is not understood fast enough
Welcome screen (iOS `OnboardingView`, Android `OnboardingScreen`): keep the layout, icons and illustration;
replace the tagline and the feature bullets with:
- tagline **"Copy your photos and videos to the storage you choose. Every copy is verified."**
- bullets (in this order):
  1. **"Your choice of destination: external SSD, SD card, NAS, WebDAV server or cloud folder"**
  2. **"Every copy is checked against the original (SHA-256)"**
  3. **"Nothing is ever overwritten or deleted"**
  4. **"Also from SD cards, DJI, Insta360, GoPro and more"**
  5. **"No account, no subscription"**

New-backup screen: while **Create** is disabled, show under it
**"To create this backup, choose what to back up and at least one destination."**
(If Create also depends on something else, e.g. a name, report it instead of inventing another wording.)

## 5. Diagnostic log shown twice (added 2026-11-27)
On iOS the log was listed in History and in Settings (Android: Settings only). It is now in Settings only; its screen
gets a **"Clear"** button (existing string), replacing the swipe-to-delete that only existed in History.

## Translations
All new strings in the 12 languages (fr de es it pt zh-Hans ru ja ko hi ar + zh-Hant derived by
`regen_hant.py`) in `IOS/PhotoVideoBackup/Resources/Localizable.xcstrings`. Android reuses them through
`REUSED` in `Android/tools/gen_android_strings.py` — so iOS goes first, Android starts from the iOS commit.
Machine translations, not proof-read by native speakers (as for the rest of the catalog).

## At the release (not now)
Guide (`Documentation/site/*.py`: welcome screenshot, privacy row, limited-access FAQ), `support/knowledge.md`,
store listings (App Store description, Play listing) rewritten around the same arguments as point 4.
