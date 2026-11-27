# PhotoVideoBackup — Project Rules for Claude

iOS app (Swift / SwiftUI) in `IOS/`, Android app (Kotlin / Compose) in `Android/`, one repository. The GitHub Pages site (root `index.html`, `privacy-policy.html`, `pcloud-callback.html`, language folders, `assets/`, `images/`, `v/`), `Documentation/` and `support/` stay at the root: the privacy-policy and pCloud redirect URLs are registered with Apple, Google and pCloud. All paths in these notes are relative to the repository root.

## Commands
- iOS: `cd IOS && make build-test`, `make test-all` (hermetic); live tests `make test-nas` / `make test-webdav` / `make test-pcloud` read their gitignored `*-config.json` from `IOS/`. `IOS/PhotoVideoBackup.xcodeproj/project.pbxproj` is the source of truth: `project.yml` is stale, do not run `xcodegen`.
- Android: `cd Android && JAVA_HOME=/opt/homebrew/opt/openjdk@17 gradle :core:test :app:assembleDebug`; strings: `python3 Android/tools/gen_android_strings.py`.
- Guide: `python3 Documentation/site/build_site.py` (runs `check_docs.py`); zh-Hant: `python3 Documentation/site/regen_hant.py`.

## Index — read only when the task needs it
- `Documentation/Engine-principles.md` — the engine rules shared by both platforms: the target name is the key, never overwrite, SHA-256 verification, the ledger, the sidecar index in each destination (offline ≠ empty). **Read before touching a backup engine.**
- `IOS/CLAUDE.md` — iOS rules and pitfalls (LanguageManager, Designed for iPad, bookmarks, engines, iCloud, Browse, IndexStore, WebDAV, pCloud…); its own index points to `IOS/docs/` (backup profiles, regression tests, low space and iCloud, LUT Grade, DiagnosticLog).
- `Android/CLAUDE.md` — the Android port: modules, platform differences, Android localization, emulator and Samba recipes, 2.8.0 port.
- `CHANGELOG.md` — version history (App Store release notes) and dated Android notes.
- `Documentation/Fiche-projet.md` — project overview, copied by Gérard into the claude.ai Project « PhotoVideoBackup ».
- `Documentation/Release-Protocol.md` — release protocol.
- Rules common to every app of a platform: `../_regles/ios.md`, `../_regles/android.md`.

## Language
**Write all UI string literals in English** — this is the source language and the xcstrings key. Translations for French (`fr`), German (`de`), Spanish (`es`), Italian (`it`), Portuguese (`pt`), Chinese Simplified (`zh-Hans`), **Chinese Traditional — Taiwan (`zh-Hant`, derived, see "Languages: 13")**, Russian (`ru`), **Japanese (`ja`), Korean (`ko`), Hindi (`hi`) and Arabic (`ar`)** (added 2026-11-15 for 2.7.0) live in `IOS/PhotoVideoBackup/Resources/Localizable.xcstrings`. The user communicates in French, but English is always the code-level string.

When adding a new user-facing string:
1. Write the English literal directly in the Swift code (SwiftUI `Text`, `Label`, `Button`, etc. auto-localize string literals).
2. For `String`-returning contexts (computed properties, ViewModels), use `String(localized: "…")`.
3. Add FR / DE / ES / IT / PT / ZH-HANS / RU / JA / KO / HI / AR translations to `Localizable.xcstrings`.
4. Also add translations to `InfoPlist.xcstrings` for any plist-level strings (`NSPhotoLibraryUsageDescription`, etc.).

**Every feature extension must include full localization.** Never ship a new view or string without its 12 translations (fr de es it pt zh-Hans zh-Hant ru ja ko hi ar) — `zh-Hant` is **not translated by hand**: write `zh-Hans`, then run `python3 Documentation/site/regen_hant.py`. This applies to every new `Text(…)`, `Label(…)`, `Button(…)`, `.navigationTitle(…)`, section header/footer, picker label, alert message, and error string — without exception.

## Documentation
- **User-facing documentation is a generated static site in 8 languages (iPhone + Android in one guide)** — GitHub Pages serves it from `main` at path `/` (`https://gduval78.github.io/PhotoVideoBackup/`; the root `index.html` and `privacy-policy.html` redirect on the browser language). The content lives in `Documentation/site/<lang>.py` (`en.py` = reference); `python3 Documentation/site/build_site.py` regenerates `en/ fr/ de/ es/ it/ pt/ zh-Hans/ ru/`, `assets/` and the two root pages, and **refuses a language whose structure differs from English**. Commit the generated folders with the sources and push `main` to publish; no separate repo or submodule. There is no `index.md` any more (Jekyll is disabled by `.nojekyll`).
- **Versioned guide (2026-11-17).** The root is the latest guide; `v/<major.minor>/` is a self-contained copy per app version (own `assets/` and `images/`), and each app opens **its own** (`AppConstants.documentationURL` iOS / `DOCUMENTATION_URL` Android, built from the build's version). A plain `build_site.py` refreshes the current version's snapshot (draft) unless `v/X.Y/.frozen` exists; **at publication run `build_site.py --snapshot X.Y --freeze`** — a frozen snapshot is never rewritten. `check_docs.py` fails when the current version's snapshot is missing. `versions.html` lists them. Commit `v/` with the rest. Protocol: `Documentation/Release-Protocol.md`.
- GitHub repo: `git@github.com:gduval78/PhotoVideoBackup.git`
- To publish: edit the `Documentation/site/*.py` files (and `images/`), run `build_site.py`, commit and `git push origin main`.
- Screenshots are in `images/` at the repo root.
- **The guide follows the builds.** `images/manifest.json` records, for every screenshot, the app version it is accurate for (`version`) and what it shows (`note`). `python3 Documentation/site/check_docs.py` (run automatically by `build_site.py`) fails when a language's `UI["version_line"]` does not name the current iOS major.minor (`MARKETING_VERSION`), when a figure has no image or no manifest entry, and **warns (STALE)** for a screenshot older than the current major.minor of its platform (`android_*` = Android `appVersion`, the rest = iOS); `--strict` turns STALE into an error. At each version bump: update `version_line`, retake or look again at every STALE screenshot, then bump its manifest `version` — never without having looked at the screen. Add a manifest entry for every new figure.
- **Taking iPhone screenshots** (2026-11-15, 2.7.0): they are 1206×2622 PNGs in English, taken in the iPhone 17 Pro simulator (`xcrun simctl io <udid> screenshot file.png`, status bar at 9:41, app launched with `-AppleLanguages "(en)"`). The simulator has 10 sample photos, enough for a backup, the report and Browse; a backup that short cannot show the progress card, and the first tap after a tab switch or a sheet dismissal is sometimes swallowed (tap twice). Use plain example names ("Anna's iPhone"). **Since 2026-11-27**: use the dedicated simulator **"PVB Screenshots"** (iPhone 17 Pro, no Apple account — the main simulator's account raises an "Apple account validation" alert) and launch with `-PVBNoNotificationPrompt` (Debug only: skips the notification alert). Clicks posted to the Simulator window (CGEvent) are unreliable: screens behind a tap still need a UI-test target or a capture by hand.
- `Documentation/UserGuide.md` only explains the generator (the guide itself is `Documentation/site/*.py`).
- **History note:** docs used to live in a `docs-publish/` submodule pointing at this same repo. That self-referential submodule caused `main` (app) and the docs line to diverge; it was removed in 2.2.1. The pre-removal docs history is preserved on the `origin/docs-backup` branch. Do **not** re-introduce a docs submodule.

## Versioning
- **Do NOT increment the version automatically** during a development or testing session.
- Increment version and build number only when the user explicitly signals readiness for App Store delivery (e.g., "on passe en production", "incrémente la version", "prépare la release").
- Version numbers are in `IOS/PhotoVideoBackup.xcodeproj/project.pbxproj` (both Debug and Release configurations).
- Rules:
  - Bug fix or minor change → increment patch: `1.0.0` → `1.0.1`
  - New feature → increment minor: `1.0.1` → `1.1.0`
  - Major redesign → increment major: `1.1.0` → `2.0.0`
- Always increment `CURRENT_PROJECT_VERSION` (build number) by 1 at the same time.
- **Patch releases and parity (Gérard's rule, 2026-11-22).** A patch release (x.y.z, z > 0) is shipped **only on the platform that has a fix**: no iOS 2.8.1 identical to 2.8.0, no empty alignment release. The next patch on either platform is numbered **z = max(iOS z, Android z) + 1**, so both platforms never reuse a number for different content (e.g. if Android has shipped 2.8.1, the next iOS fix is 2.8.2). Minor fixes (e.g. the Android insets/tablet-width fixes of 2026-11-22, commit 88f801d) are **not** shipped alone: they wait for the next release.. The "same features for x.y" rule is unchanged: it applies to minor/major versions, not to patches.

## Documentation maintenance — checklist for every build delivered

**At each build delivered (TestFlight / closed test / store), do the following. During development the guide and the support knowledge do not need to be up to date (Gérard's rule, 2026-11-20, see `../CLAUDE.md`):**

1. **Update `Documentation/site/en.py`, then the 7 other languages** (`fr de es it pt zh ru` — same sections/blocks, button names taken from `Localizable.xcstrings`), and run `build_site.py` (it fails if a language drifts). Version line is in each file's `UI["version_line"]`. The user cannot do this without reading the code; you can.
2. **Update the privacy policy** (`PRIVACY` in each language file) if the app starts touching new data or the network.
3. **Update the Version Changelog** in `CHANGELOG.md`.
4. **Retake the screenshots that changed** — iPhone ones can be taken in the simulator (see above), Android ones need the emulator/device; then update `images/manifest.json`. List what could not be retaken (`check_docs.py` prints it as STALE) and what the screen should show, so the user knows exactly what to capture. Common candidates:
   - Settings screen: any time a new setting is added or a section changes
   - Dashboard/History/Report: any time a new status, badge, or row format changes
   - Browse tab: any time navigation depth or grid layout changes
5. **Update `support/knowledge.md`** (curated notes read by the support agent) with the new feature / limit / known issue and the version it appears in, and bump `latest_version` in `support/agent.json` **when a store build is delivered**.
6. **Tag the delivery** so the support agent picks the new knowledge up: after the build is submitted, `git tag release-<version>` (e.g. `release-ios-2.7.0`, `release-android-1.1.0`) and `git push origin <tag>`. The agent reads `support/agent.json`, `support/knowledge.md` and the docs **at the newest `release-*` tag** — no agent redeploy needed.
7. **Commit the docs with the rest** — the generated site folders and `images/` live on `main`; a normal `git push origin main` publishes the site (Pages builds from `main` root). No separate repo/submodule.
8. **Update `Documentation/Fiche-projet.md`** at each release (state, next steps, where to find what), then remind Gérard to copy it into the claude.ai Project « PhotoVideoBackup ».

**What you cannot do alone (flag to the user):**
- Take screenshots on a real device or simulator
- Verify App Store Connect metadata or pricing
- Submit to the App Store

## IAP price
- Pro upgrade price: **$1.99** (changed from $4.99).
- Price is referenced in `Configuration.storekit`, `Products.storekit`, and `Documentation/site/*.py` (the guide says "one-time purchase" without a figure).
- The real price on the App Store is set in **App Store Connect → Pricing and Availability** — the `.storekit` files only affect the simulator and TestFlight.

**Versioning (Android)**: `versionName`/`versionCode` in `Android/app/build.gradle.kts`; same rule as iOS — do **not** bump during development, only when the user signals a release. **Rule (restated by the user 2026-11-15): version x.y.z on iOS and x.y.z on Android have the SAME features.** A feature released on one platform under a number is not under that number until the other has it too — no "alignment-only" release of an empty version (an Android 2.7.0 without the profiles was refused and its Play draft deleted). Consequence: iOS 2.7.0 (backup profiles) stays TestFlight-only — no App Store submission, no merge to `main`, no `release-ios-2.7.0` tag — until Android 2.7.0 has the profiles; both ship together. **Android and iOS share the same `versionName`** (decided 2026-10-22): the first Android release is 2.6.0, and from now on both platforms are bumped to the same number at each delivery. `versionCode` is derived in `build.gradle.kts` from `versionName` (major×10000 + minor×100 + patch: 2.6.0 → 20600), so it always grows; the iOS build number stays independent. Git tags: `release-ios-X.Y.Z` / `release-android-X.Y.Z`. Release signing reads `Android/keystore.properties` (gitignored, like `Android/keystore/`); the keystore must be backed up outside the repo.
## Languages: 13 — zh-Hant added 2026-11-17; variants of pt and es

- **Traditional Chinese (Taiwan), `zh-Hant`**, is *derived* from `zh-Hans`, never edited by hand: `Documentation/site/hant_convert.py` (Taiwan vocabulary table `PHRASES` — 檔案, 影片, 軟體, 設定, 連線, 資料夾… — plus 「」 quotes, then ICU `Hans-Hant` via `hans2hant.swift`, macOS + `swiftc`). `python3 Documentation/site/regen_hant.py` rewrites the iOS catalogs (`Localizable` / `InfoPlist`) and the guide `zh-Hant.py`; `gen_android_strings.py` (→ `values-b+zh+Hant`) and `make_play_listing.py` (→ `zh-TW`) derive theirs when they run. **Run `regen_hant.py` after any `zh-Hans` change or any `PHRASES` edit.** Wiring: `LanguageManager` / `SettingsView` pickers (`简体中文` / `繁體中文`), `knownRegions`, Android `resourceConfigurations` (`b+zh+Hant`), `locales_config.xml`, `LANGUAGES`, `build_site.py` (browser `zh-TW/HK/MO/Hant` → `zh-Hant`). Machine translation: **not proof-read by a Taiwanese speaker.**
- **`pt` is European Portuguese (pt-PT)** as shipped (ficheiro, definições, utilizador, ecrã…) and `es` is **neutral Spanish with tuteo** (usable in Spain and Latin America). The store listings follow: App Store `pt-PT` / `es-ES`, Play `pt-PT` / `es-ES`. **Brazil is not served in its own variant** — the biggest Portuguese-speaking market; `pt-BR` (and an `es-MX`/`es-419` listing) is the next candidate, to be decided from App Store Connect territory statistics. The guide's FAQ states these variants.
- Adding a language later: only on territory statistics, in waves, with native proof-reading (see `Documentation/Release-Protocol.md`).
## Languages: 12 (2.7.0) — ja, ko, hi, ar added 2026-11-15

- **Guide**: `Documentation/site/{ja,ko,hi,ar}.py` generated from the English structure; `build_site.py` has `RTL = {"ar"}` (adds `<html dir="rtl">`) and `assets/style.css` uses logical properties (`margin-inline-end`, `padding-inline-start`, `border-inline-start`, `text-align:start`). The FAQ "Which languages?" answer lists the 12 languages in all of them.
- **Known limit**: the four translations were written by the assistant and have **not been proof-read by a native speaker** — have each reviewed before the release (terminology, tone, button names). Android's URL line in Arabic shows the trailing slash on the wrong side (bidi); cosmetic.
