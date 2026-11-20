# PhotoVideoBackup iOS — DiagnosticLog

All paths in these notes are relative to the repository root.

## DiagnosticLog — crash tracing

`Modules/IndexStore/DiagnosticLog.swift` — append-only log, serialized on a background queue, safe to call from any thread or actor.

**File location:** `Documents/pvb_diagnostic.log` — survives app updates, visible in Files app, max 1000 lines (pruned at launch).

**API:**
```swift
DiagnosticLog.write("[TAG] message")                         // any context
DiagnosticLog.pruneAndMarkLaunch(appVersion: "2.0.1")       // call once in App.init()
DiagnosticLog.installObservers()                            // call once in App.init() — lifecycle/memory/thermal breadcrumbs
DiagnosticLog.markUIReady()                                 // call in ContentView.onAppear (logs once)
```

**System-metric helpers (cheap, side-effect-free, safe from any context):**
- `DiagnosticLog.envSnapshot()` → `"mem=95/3072MB disk=4200MB thermal=nominal lowpower=off lang=fr-FR applang=auto"` — used/total RAM (`phys_footprint`, what iOS jetsam watches), free disk, thermal state, low-power mode, **phone language** (`lang=`) and **in-app language override** (`applang=`, `auto` = follows system). Use these to reply to a user in their language.
- `DiagnosticLog.memoryTag` → compact `"mem=95/3072MB"` for high-frequency lines.
- `memoryFootprintMB()` (via `task_vm_info` / `phys_footprint`), `freeDiskMB()`, both return `-1` on failure.

**Tags in use:**
| Tag | Where written |
|---|---|
| `[LAUNCH]` | App.init — device model (e.g. `iPhone16,2`), iOS version, **+ `envSnapshot()`** (RAM/disk/thermal/lowpower/lang) |
| `[STORE_OK]` | IndexStore.init — SwiftData store opened successfully: `persistent`, `reopened after reset`, or `in-memory`. Its **absence** after `[LAUNCH]` = crash/hang during store init |
| `[UI_READY]` | ContentView.onAppear (once) — proves the UI rendered; its **absence** after `[LAUNCH]`/`[STORE_OK]` = early crash before first frame |
| `[STARTUP_OK]` | DashboardViewModel.onAppear — cold-start finished, UI interactive; summary `store=/destinations=/sources=/premium=`. **This line = the app started without problem** |
| `[LIFECYCLE]` | installObservers — `background` / `foreground` (+ memoryTag) / `terminate` |
| `[THERMAL]` | installObservers — thermal state changed (+ envSnapshot) |
| `[POWER]` | installObservers — low-power mode toggled |
| `[DATA_PROTECTION]` | installObservers — device locked/unlocked (protected data un/available) |
| `[STORE_RESET]` | IndexStore when SwiftData container is recreated |
| `[SCAN_START]` | DashboardViewModel before PHLibraryScanner / MediaScanner |
| `[SCAN_ERROR]` | DashboardViewModel if scan throws |
| `[BACKUP_START]` | DashboardViewModel — source, file count, destination count, **+ memoryTag** |
| `[PROGRESS]` | Both engines every 50 files — index, totals, **memoryTag**, current filename |
| `[BACKUP_END]` | DashboardViewModel — copied/skipped/failed/limited, **+ memoryTag** |
| `[COPY_ERROR]` | Both engines on per-file export or write failure |
| `[MEMORY_WARNING]` | installObservers on `UIApplication.didReceiveMemoryWarningNotification` (+ envSnapshot) |
| `[BACKGROUND_EXPIRED]` | DashboardViewModel background task expiry handler |
| `[NAS]` / `[NAS_ERROR]` | NAS config save / SMB connect / test-connection failures |

**UI:** History tab → "Diagnostic" section → tap row to view → envelope button sends via `mailto:` with log content in body to `photovideobackup@icloud.com`. Swipe left on the row to delete.

**Was the startup clean?** A healthy cold start writes this exact chain, in order:
`[LAUNCH]` → `[STORE_OK]` → `[UI_READY]` → `[STARTUP_OK]`.
If all four are present, the app started without problem. Where the chain **stops** pinpoints the failure stage:
- stops at `[LAUNCH]` → crash/hang during App.init or SwiftData store open (no `[STORE_OK]`);
- `[STORE_OK]` but no `[UI_READY]` → crash between store open and first frame render;
- `[UI_READY]` but no `[STARTUP_OK]` → crash during the initial `onAppear` (destination/source loading, network monitor).
A `[STORE_OK]` reading `reset`/`in-memory` (or a `[STORE_RESET]`) means the app launched but the history DB was recovered — functional, history lost.

**Reading a crash report:**
- Log ends at `[LAUNCH]` with **no `[UI_READY]`** → crash before the first frame (framework load, SwiftData init, or App.init).
- Log ends on `[BACKUP_START]` or `[PROGRESS]` without a following `[BACKUP_END]` → crash during the copy; the last `[PROGRESS]` line narrows it to a 50-file window and names the file.
- **Memory-kill (jetsam) signature:** rising `mem=` on `[PROGRESS]` lines, often a `[MEMORY_WARNING]` just before the cut, and no crash log — the higher `mem=` approaches total RAM (tight on 3 GB devices like the iPhone XR / `iPhone11,8`), the more likely iOS terminated the app.
