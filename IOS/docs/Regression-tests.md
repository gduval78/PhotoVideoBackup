# PhotoVideoBackup iOS — regression tests

All paths in these notes are relative to the repository root.

## Regression test system

Target XCTest `PhotoVideoBackupTests` added to the project. **No production code was modified.**

### Architecture

Tests run on **"My Mac (Designed for iPad)"** — no iOS simulator needed. Execution takes < 1 s for a full scenario run.

The system has two layers:
- **Support/** — DSL infrastructure (simulators, assertions, base class)
- **ScenarioTests/** — one file per feature area, one `func test_…` per scenario

### Simulated peripherals

A `SimulatedSDCard` creates a real temp directory in `/tmp/` that mirrors the exact DCIM structure the production scanners expect. A `SimulatedSSD` creates an empty temp directory used as the backup destination. Both are cleaned up in `tearDown()`.

| Peripheral | DCIM structure created |
|---|---|
| `.djiMini3Pro` | `DCIM/DJI_0001/` — files inside |
| `.dji360` | `DCIM/100MEDIA/` — files inside |
| `.insta360X5` | `DCIM/` — files directly inside |
| `.generic` | files at root, no DCIM |

`TestFile(name:sizeInBytes:date:)` creates a real file filled with `0xAB` bytes. **Set `date:` explicitly** so that `FolderOrganization.destinationURL` produces a deterministic path (tests use `Date.scenarioDefault` = 2024-01-14 UTC).

### DSL vocabulary (ScenarioTestCase methods)

```swift
// Peripherals
let sd  = sdCard(.djiMini3Pro, named: "DJI Mini 3 Pro", files: [...])
let ssd = ssd(named: "TravelSSD")

// Settings (maps directly to the same UserDefaults keys as production)
use(.folderOrganization(.byDate))
use(.maxFiles(2))
use(.additionalExtensions(["gpx"]))

// Run the real scanner + engine (no mocks)
await backup(from: sd, to: ssd)

// Assertions
expect(.copied(2))
expect(.skipped(0))
expect(.failed(0))
expect(.partial)                                          // wasLimited=true
expect(.fileExists("DJI Mini 3 Pro/2024-01-14/file.MP4", on: ssd))
expect(.fileAbsent("file.DNG", from: ssd))
```

### Scenario comment convention (mandatory)

Every `func test_…` must open with a structured comment:

```swift
// SCENARIO: Short title (one line)
// What specific behavior this verifies — written for a human reader,
// not for the implementation. Mention edge cases if any.
func test_something() async throws {
```

### How to add a new scenario

1. Open the appropriate file in `ScenarioTests/` (or create a new `XxxTests.swift` that subclasses `ScenarioTestCase`).
2. Add the new file to the `PhotoVideoBackupTests` target in Xcode (or add its UUIDs to `project.pbxproj`).
3. Write the function with the mandatory comment, then DSL commands.
4. Run `make test-scenario` to verify.

### Running tests

```bash
make test-scenario   # BackupFromSDCardTests only
make test-all        # entire PhotoVideoBackupTests target (Mac "Designed for iPad")
make testiphone      # entire target on iPhone 17 Pro simulator
make build-test      # compile only, no execution
```

### project.pbxproj UUID block reserved for test target

All test-related UUIDs start with `CC000000000000000000` to avoid collisions. Do not reuse these prefixes for app-side objects. When adding new test files, use UUIDs of the form `CC00000000000000001XXX00` (fileRef) and `CC00000000000000002XXX00` (buildFile), incrementing XXX beyond `008`.

### Testing NAS / remote logic without a live share

The engines that touch SMB cannot run in a unit test (no live NAS, and `PHBackupEngine` also needs Photos). The strategy is to **keep the risky decisions as pure, target-agnostic functions** and test those against a fake remote:

- `resolveCoverage(targets:relativePath:size:sha256:adoptUnknown:ledger:)` (`BackupTarget.swift`) — the whole "is this source already at the destination" decision, target-agnostic; the ledger is a closure so tests feed it a table. `RemoteDedupTests` locks it against a fake NAS: a ledger hit covers a retouched file, a path recorded for another source moves to the next name, an unknown name is adopted with the profile on and compared by checksum with it off, an empty checksum covers nothing.
- `isPath(_:underRoot:)`, `relativePath(_:withCollisionIndex:)`, `uniqueRelativePath(_:targets:)` — path containment and collision-free naming, covered in `DeduplicationEdgeCaseTests` (which also runs end-to-end scenarios: renamed destination file is still a duplicate, same name/size/different content is copied under `-1` without touching the original, identical content under two source names is stored once).
- `FakeRemoteTarget` (`Support/`) — an in-memory `RemoteBackupTarget` backed by a temp directory. `upload` copies into the tree and increments `uploadCount`; `seed(...)` places a file as if a prior run had uploaded it. A test asserts `uploadCount == 0` to prove no bandwidth was spent.

**When adding remote behaviour, push the decision into a pure function and test it there** — do not try to drive the engine.

**Live NAS integration test (`make test-nas`).** `LiveNASIntegrationTests` does a real SMB round-trip (connect → upload → SHA-256 verify → dedup re-check → delete) against a NAS described by `nas-test-config.json` at the repo root. That file holds credentials, is gitignored (bare filename, so it is ignored at any path), and is read at runtime — never committed, never printed. Two constraints learned the hard way:
- **It must run on the iOS Simulator, not "Designed for iPad".** A Mac-sandboxed Designed-for-iPad test process cannot read a file outside its container (`readable=false`), so it can never load the credentials; the simulator can. `make test-nas` pins the simulator destination.
- **`make test-all` excludes it via `-skip-testing`** — that flag, not an env var, is the hermetic boundary (a Designed-for-iPad bundle does not inherit the shell environment, so env-var gating is unreliable). The test also self-skips when the config file is absent, so it is safe on any machine.
- Connection reuses `DestinationManager.makeSMBTarget(from:password:)`, split out of `makeSMBTarget()` specifically so the test connects from its own credentials without touching the user's saved NAS config. Cleanup uses `SMBTarget.delete(forRelative:)`.

### What the tests do NOT cover (and why)

- **PHBackupEngine** — requires `PHPhotoLibrary` / `PHAsset`, which cannot be seeded in a unit test without the real Photos framework. Test this manually on device.
- **DestinationManager bookmarks** — security-scoped bookmarks are sandbox-tied; no meaningful test possible outside the real app sandbox.
- **UI interactions** — DashboardView, SettingsView, etc. are excluded by design; they have no logic to test independently.
- **BackupBrowserViewModel / Browse tab** — assertions stop at the filesystem level (`FileManager.fileExists`); no Browse-layer code is invoked. This is intentional: (1) `BackupBrowserViewModel.startAccess()` requires a real security-scoped bookmark, which cannot be created in a unit test sandbox; (2) thumbnail generation (ImageIO / AVAssetImageGenerator) requires real media files, not the dummy `0xAB` byte fixtures used in tests. The filesystem check is sufficient: if `expect(.fileExists(...))` passes, `BackupBrowserViewModel` will find the file when it enumerates the same directory — it performs no additional validation beyond `FileManager.contentsOfDirectory`.
