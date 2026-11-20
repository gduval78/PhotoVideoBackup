# PhotoVideoBackup iOS — streamed export and iCloud eviction

All paths in these notes are relative to the repository root.

## Streamed export — backing up with little free space

`PHBackupEngine` used to export every asset to `temporaryDirectory` before copying it out, so the **device volume had to hold the whole file** even when the destination was an external SSD. A 4 GB video needed 4 GB free on the iPhone.

**Local-only sessions now stream.** `streamAssetToDestinations` writes chunks from `PHAssetResourceManager.requestData(for:options:dataReceivedHandler:completionHandler:)` straight to every destination `FileHandle`, folding each chunk into a running SHA-256.

- **Backpressure is free.** Photos calls `dataReceivedHandler` on a serial queue; returning from the handler is what paces delivery. Writing inside the handler means nothing buffers — footprint is one chunk regardless of file size. No semaphore, no `AsyncStream`, no deadlock risk.
- **The chunk must be copied.** The header states the buffer's lifetime is not guaranteed beyond the handler — always `Data(data)`.
- **No cancellation on total disconnection.** When every destination dies the sink stops writing but the request runs to completion; cancelling risks never receiving the completion handler, which would hang the copy.
- **Local destinations are fully independent (fixed after the 3-destination report).** Losing or filling one local destination must never stop another. Two places enforce this:
  - **Setup:** `openDestinationHandles` opens one handle per destination and drops any whose volume is gone (SSD unplugged) into a `disconnected` list instead of aborting the rest. Previously all-or-nothing, so after the SSD disconnected every subsequent file threw at setup and iCloud silently stopped. A creation failure on a *still-reachable* volume is a real error and rethrows. Unit-tested by `DestinationIndependenceTests` (including SSD-in-slot-1, the field ordering).
  - **Mid-write:** `ChunkSink.write` drops **only** the offending destination on a write failure and keeps writing to the rest. An earlier version set a single global failure, so a full iCloud Drive folder (a "real error" on a still-reachable volume) would have taken a healthy SSD down with it. A vanished volume and a real error now differ only in log tag (`[DISC_ERROR]` vs `[COPY_ERROR]`); both drop just that destination. Both are surfaced as `disconnected` in the `StreamResult`, so the file is partial there and a re-run picks it up. Not unit-tested — `ChunkSink` is private and needs a failing `FileHandle` write; it mirrors the tested setup-path logic.
- **Only NAS-*only* sessions stage.** `canStream = !localTargets.isEmpty`. When both a local and a remote destination are present, the asset is streamed to the local one and the SMB upload then reads *that* file — it lives on the external volume, so no staging copy touches the device. If every local destination dies mid-copy there is nothing to upload from, and the code falls back to `exportToTemp` rather than letting a disconnected SSD take the NAS down with it.
- **The dedup decision is made before any write** (hash pass), so a duplicate is never written, let alone uploaded.

**AMSMB2 has no incremental upload — do not try again.** All three public write APIs need the whole file at once: `uploadItem(at:)` takes a URL, `write(data:)` takes a full `Data`, and `write(stream:)` looks like streaming but is not — `AsyncInputStream.prefetchData()` drains the sequence as fast as it can into one `Data` and `read()` only advances an offset without ever purging consumed bytes, so the entire file ends up in RAM. That is strictly worse than a staging file on disk (jetsam kills the app on a 4 GB video). `SMB2FileHandle`, which does support incremental writes, is internal to the package. Streaming to a NAS-only destination would require patching `prefetchData` upstream.
- **`FileCopyEngine` never staged anything** — it reads straight from the source file. SD card / drone workflows are unaffected by all of this.

**Dedup happens before the streamed write.** The Photos engine hashes the asset in a read-only pass first (see "Deduplication"), so the streamed path never writes content that is already covered — there is no post-hoc rollback deleting just-written files any more.

**Not covered by tests.** The regression suite exercises `FileCopyEngine`; `PHBackupEngine` needs `PHPhotoLibrary` and cannot be seeded in a unit test. The streamed path requires device validation.

## iCloud eviction — freeing device space during a backup

`Modules/ICloudEviction/ICloudEvictionManager.swift`. A destination in an **iCloud Drive folder** sits on the device volume, so the streamed copy stays there until iCloud uploads it. Without eviction, a backup to iCloud accumulates copies of what is already in the cloud and fills the phone.

**Verified on device** (`ICloudEvictionProbe`, verdict `EVICT_OK`): `evictUbiquitousItem` works on a *user-picked* iCloud Drive folder — a security-scoped URL outside the app's own ubiquity container — with **no iCloud entitlement**. This is what makes CloudKit unnecessary for freeing space; do not revisit that.

- **The upload gate is not optional.** Every eviction is gated on `isUploaded && !isUploading`. `isUploaded` alone only means "some data is present in the cloud". A file that cannot be positively confirmed is left alone — absence of evidence never authorises an eviction.
- **A throw-free `evictUbiquitousItem` is not proof.** `evictIfUploaded` re-checks that `downloadingStatus == .notDownloaded` before counting the bytes as reclaimed.
- **`URL` caches resource values** — every poll rebuilds the URL, or the upload appears never to finish.
- **Eviction runs after SHA-256 verification**, never before: verifying re-reads the destination, and reading an evicted file pulls it straight back down from iCloud.
- **Files are queued only after surviving the dedup rollback**, so a duplicate deleted post-hoc never lands on the pending list.
- **Blocking only under pressure.** After each file a cheap non-blocking pass evicts whatever is ready. Only when free space drops below `PHBackupEngine.lowSpaceWatermark` (1 GB) does the run block on uploads. A phone with room to spare runs at full speed.
- **One stall per run, not one per file.** If a blocking pass hits its 120 s deadline, `ReclaimResult.stalled` is set and the engine stops blocking for the rest of the session (`evictionStalled`). Uploads that are not progressing (no network, iCloud quota exhausted) would otherwise crawl the backup to 2 min/file for no gain.
