import Foundation
import Observation
import UIKit
import UserNotifications
import Network

@Observable
@MainActor
final class DashboardViewModel {

    // MARK: State

    private(set) var destinationStatuses: [DestinationStatus] = []
    private(set) var currentProgress: CopyProgress?
    private(set) var isRunning: Bool = false
    /// Coarse pre-copy phase, so the UI can acknowledge the tap instantly and show that the
    /// source is being analyzed — before per-file `currentProgress` starts flowing. Nil when idle.
    private(set) var backupPhase: BackupPhase?
    /// True while a backup is running that includes a NAS (remote) destination.
    private(set) var currentBackupUsesNAS: Bool = false
    /// Display names of the destinations the running backup writes to — used to label the
    /// copy phase ("Copying to <name>…"). Empty when idle.
    private(set) var currentDestinationNames: [String] = []
    /// True after the user tapped Stop, until the run halts at the next file boundary.
    private(set) var isCancelling: Bool = false
    /// Best-effort: true when the underlying transport is likely mobile data (see NWPathMonitor + VPN heuristic).
    private(set) var isLikelyCellular: Bool = false
    private(set) var sessions: [BackupSession] = []
    private(set) var lastCompletedSession: BackupSession?
    private(set) var completedSessionID: UUID?
    var backupError: String?
    /// Set when a Photos backup to iCloud Drive is about to start on a nearly full iPhone: the view
    /// asks for a confirmation first. Holds the free space shown in the message.
    var iCloudWarningFreeBytes: Int64? = nil
    /// The profile run waiting behind that confirmation (nil for the Advanced-screen button).
    private var pendingRun: ProfileRun? = nil
    private var pendingSource: ExternalSource? = nil
    private(set) var completionBanner: CompletionBanner?
    private(set) var estimatedSecondsRemaining: Double?
    private(set) var shouldRequestReview: Bool = false

    /// Persisted list of user-selected external sources (SD cards, USB drives).
    private(set) var externalSources: [ExternalSource] = []

    var hasConnectedDestination: Bool {
        destinationStatuses.contains { $0.isConnected }
    }

    /// Pre-copy phases surfaced to the user before the engine yields per-file progress.
    enum BackupPhase: Equatable {
        case preparing              // resolving destinations / connecting to the NAS
        case scanning(found: Int)   // enumerating the source; N media files found so far
        case copying                // engine running — per-file detail lives in `currentProgress`
    }

    struct CompletionBanner: Sendable {
        let status: SessionStatus
        let partialReason: PartialReason
        let copiedCount: Int
        let skippedCount: Int
        let failedCount: Int
        let totalBytesCopied: Int64
        let durationSeconds: Double
        let sourceName: String
        let verifiedCount: Int
        /// Short labels of the destinations of the run, captured when it started.
        var destinationNames: [String] = []
        /// A photo-library run that could see only the photos the user selected.
        var limitedAccess = false

        /// The destination labels joined by ", ", or nil when there is none to show.
        static func joinedDestinations(_ names: [String]) -> String? {
            let cleaned = names.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return cleaned.isEmpty ? nil : cleaned.joined(separator: ", ")
        }
    }

    func dismissCompletionBanner() { completionBanner = nil }
    func clearReviewRequest()      { shouldRequestReview = false }

    // MARK: Private

    private let libraryEngine = PHBackupEngine()
    private let fileEngine    = FileCopyEngine()
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    private let pathMonitor = NWPathMonitor()
    private var pathMonitorStarted = false

    /// Starts network-type monitoring. When a VPN (Tailscale) is active the primary interface is
    /// `.other`, so we fall back to inspecting the available physical interfaces (Wi-Fi absent +
    /// cellular present ⇒ likely on mobile data).
    private func startNetworkMonitoring() {
        guard !pathMonitorStarted else { return }
        pathMonitorStarted = true
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let cellular: Bool
            if path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet) {
                cellular = false
            } else if path.usesInterfaceType(.cellular) {
                cellular = true
            } else {
                let hasWifi     = path.availableInterfaces.contains { $0.type == .wifi }
                let hasCellular = path.availableInterfaces.contains { $0.type == .cellular }
                cellular = !hasWifi && hasCellular
            }
            Task { @MainActor [weak self] in self?.isLikelyCellular = cellular }
        }
        pathMonitor.start(queue: DispatchQueue(label: "PhotoVideoBackup.network", qos: .utility))
    }

    /// Requests cancellation of the running backup — it halts at the next file boundary and the
    /// session is marked partial.
    func requestCancel() {
        guard isRunning else { return }
        isCancelling = true
        DiagnosticLog.write("[BACKUP_CANCEL] user requested stop")
        Task { await libraryEngine.requestCancel() }
        Task { await fileEngine.requestCancel() }
    }

    /// Wraps resolved local destination URLs as `BackupTarget`s for the copy engines.
    private func localTargets(_ urls: [URL]) -> [BackupTarget] {
        urls.map { LocalFileTarget(root: $0, displayName: DestinationManager.shared.destinationLabel(for: $0)) }
    }

    /// Full backup target set: local volumes plus the NAS (SMB) when configured, enabled,
    /// reachable, and the user is Pro. Connecting to the NAS happens here, once per backup.
    private func resolvedTargets(localURLs: [URL], run: ProfileRun? = nil) async -> [BackupTarget] {
        var targets = localTargets(localURLs)
        guard StoreManager.shared.isPremium else { return targets }
        if let run {
            // A profile connects to each of its own servers: the typed connection says how.
            for server in run.servers {
                if let target = await server.connection.connect(password: server.password) { targets.append(target) }
                else { DiagnosticLog.write("[SERVER_ERROR] unreachable: \(server.connection.label)") }
            }
        } else if let smb = await DestinationManager.shared.makeSMBTarget() {
            targets.append(smb)
        }
        return targets
    }

    private var backupStartDate: Date?

    // MARK: - Background execution

    /// Message to show when the device cannot hold the transient copies this backup needs, or nil
    /// when there is room. A refusal is always logged so it can be traced after the fact.
    private func diskSpaceError(smallestFileBytes: Int64,
                                targets: [BackupTarget],
                                usesStagingCopy: Bool) -> String? {
        let need = DiskSpacePreflight.check(smallestFileBytes: smallestFileBytes,
                                            destinations: targets,
                                            usesStagingCopy: usesStagingCopy)
        // A nil availableBytes means the volume could not be read; isSatisfied fails open in that
        // case, so reaching here guarantees we have a real figure to show.
        guard !need.isSatisfied, let availableBytes = need.availableBytes else { return nil }

        DiagnosticLog.write("[DISKSPACE] refused required=\(need.requiredBytes) available=\(availableBytes) smallest=\(need.smallestFileBytes) deviceCopies=\(need.deviceCopies)")

        let locale = LanguageManager.shared.currentLocale
        let required  = need.requiredBytes.formatted(.byteCount(style: .file).locale(locale))
        let available = availableBytes.formatted(.byteCount(style: .file).locale(locale))
        return String(localized: "Not enough free space on this device. This backup needs \(required) but only \(available) is available. Free up space and try again.")
    }

    private func beginBackgroundExecution() {
        UIApplication.shared.isIdleTimerDisabled = true
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "PhotoVideoBackup.copy") { [weak self] in
            DiagnosticLog.write("[BACKGROUND_EXPIRED] iOS reclaimed background task — backup may have been cut short")
            self?.endBackgroundExecution()
        }
    }

    private func endBackgroundExecution() {
        UIApplication.shared.isIdleTimerDisabled = false
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }

    // MARK: - ETA tracking

    private func resetSpeedTracking() {
        backupStartDate = nil
        estimatedSecondsRemaining = nil
    }

    private func updateSpeedEstimate(_ progress: CopyProgress) {
        let p = progress.overallProgress
        guard p > 0.01 else { return }
        let start = backupStartDate ?? Date()
        if backupStartDate == nil { backupStartDate = start }
        let elapsed = Date().timeIntervalSince(start)
        guard elapsed >= 5.0 else { return }
        estimatedSecondsRemaining = elapsed / p * (1.0 - p)
    }

    // MARK: - Notifications

    func requestNotificationPermission() {
        #if DEBUG
        // Guide screenshots (simulator): `-PVBNoNotificationPrompt` keeps the system alert off the screen.
        if ProcessInfo.processInfo.arguments.contains("-PVBNoNotificationPrompt") { return }
        #endif
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    private func sendCompletionNotification(_ banner: CompletionBanner) {
        let content = UNMutableNotificationContent()
        content.sound = .default
        switch banner.status {
        case .failed:
            content.title = String(localized: "Backup Failed")
            content.body  = String(localized: "No files were copied — open the Report for details · \(banner.sourceName)")
        case .partial:
            content.title = String(localized: "Partial Backup")
            switch banner.partialReason {
            case .disconnected:
                content.body = String(localized: "\(banner.copiedCount) copied — destination disconnected. Reconnect and run again · \(banner.sourceName)")
            case .cancelled:
                content.body = String(localized: "\(banner.copiedCount) copied — stopped. Run again to continue · \(banner.sourceName)")
            case .iCloudFull:
                content.body = String(localized: "\(banner.copiedCount) copied — your iCloud storage is full, backup stopped. Free up iCloud space or choose another destination · \(banner.sourceName)")
            case .destinationError:
                content.body = String(localized: "\(banner.copiedCount) copied — a destination is full or reported an error. Check the Report · \(banner.sourceName)")
            case .lowSpace:
                content.body = String(localized: "\(banner.copiedCount) copied — iPhone storage is low, backup paused. Free up space and run again · \(banner.sourceName)")
            case .fileLimit, .none:
                content.body = String(localized: "\(banner.copiedCount) copied — file limit reached · \(banner.sourceName)")
            }
        case .completed where banner.failedCount > 0:
            content.title = String(localized: "Backup finished with errors")
            content.body  = String(localized: "\(banner.copiedCount) copied · \(banner.failedCount) failed — \(banner.sourceName)")
        default:
            content.title = String(localized: "Backup Complete")
            content.body  = String(localized: "\(banner.copiedCount) copied · \(banner.skippedCount) skipped — \(banner.sourceName)")
        }
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - Review request

    private func considerRequestingReview(copiedCount: Int) {
        guard copiedCount >= 10 else { return }
        let ud = UserDefaults.standard
        let count = ud.integer(forKey: "review.successfulBackupCount") + 1
        ud.set(count, forKey: "review.successfulBackupCount")
        let lastDate = ud.object(forKey: "review.lastReviewRequestDate") as? Date ?? .distantPast
        let daysSinceLast = Date().timeIntervalSince(lastDate) / 86_400
        guard (count == 3 || count % 15 == 0) && daysSinceLast >= 60 else { return }
        ud.set(Date(), forKey: "review.lastReviewRequestDate")
        shouldRequestReview = true
    }

    // MARK: - Lifecycle

    func onAppear() {
        startNetworkMonitoring()
        if IndexStore.shared.didResetHistory {
            backupError = String(localized: "The backup history database was corrupted and has been reset. Your files on the SSD are untouched.")
            DiagnosticLog.write("[STORE_RESET] user notified")
        }
        refreshDestinationStatuses()
        refreshSessions()
        loadPersistedSources()
        // Cold-start completed cleanly and the UI is interactive. The presence of this line
        // (after [LAUNCH] → [STORE_OK] → [UI_READY]) is the positive proof the app started fine.
        DiagnosticLog.write("[STARTUP_OK] store=\(IndexStore.shared.didResetHistory ? "reset" : "ok") destinations=\(destinationStatuses.count) sources=\(externalSources.count) premium=\(StoreManager.shared.isPremium)")
        // Two-pass retry: iOS (especially via a powered USB hub with USB-A ports) may not have
        // fully mounted all external volumes by the time onAppear fires.
        // 800 ms covers most USB-C direct connections; 3 s covers slower USB-A enumeration.
        Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            refreshDestinationStatuses()
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            refreshDestinationStatuses()
        }
    }

    // MARK: - Destinations

    func refreshDestinationStatuses() {
        let dm = DestinationManager.shared
        var statuses: [DestinationStatus] = (0...1).compactMap { index in
            let key        = dm.key(for: index)
            guard dm.isConfigured(forKey: key) else { return nil }
            let folderPath = dm.folderName(forKey: key)
            let savedName  = UserDefaults.standard.string(forKey: key + ".displayName") ?? ""
            // Resolve bookmark once — avoids the double-resolution that occurred when
            // displayName() and resolveBookmark() were called separately.
            guard let url = dm.resolveBookmark(forKey: key) else {
                return DestinationStatus(id: UUID(), displayName: savedName,
                                         folderPath: folderPath, rootURL: nil,
                                         totalCapacity: 0, availableCapacity: 0,
                                         isConnected: false)
            }
            return destinationStatus(for: url, folderPath: folderPath, savedName: savedName)
        }
        // NAS: show a config-based row immediately; connection + capacity are filled in async.
        if let cfg = dm.loadNASConfig(), cfg.isComplete {
            statuses.append(DestinationStatus(id: UUID(), displayName: cfg.label, folderPath: "",
                                              rootURL: nil, totalCapacity: 0, availableCapacity: 0,
                                              isConnected: false, isRemote: true))
        }
        destinationStatuses = statuses
        retryOfflineSources()
        refreshNASStatus()
    }

    /// Connects to the NAS in the background and replaces its row with live connection + capacity.
    private func refreshNASStatus() {
        guard DestinationManager.shared.isNASConfigured() else { return }
        Task {
            guard let nas = await DestinationManager.shared.nasStatus() else { return }
            destinationStatuses.removeAll { $0.isRemote }
            destinationStatuses.append(nas)
        }
    }

    private func destinationStatus(for url: URL, folderPath: String, savedName: String) -> DestinationStatus {
        _ = url.startAccessingSecurityScopedResource()
        defer { url.stopAccessingSecurityScopedResource() }

        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
            .volumeLocalizedNameKey
        ]

        guard let vals  = try? url.resourceValues(forKeys: keys),
              let total = vals.volumeTotalCapacity, total > 0 else {
            return DestinationStatus(id: UUID(), displayName: savedName,
                                     folderPath: folderPath, rootURL: url,
                                     totalCapacity: 0, availableCapacity: 0,
                                     isConnected: false)
        }

        let availableImportant = vals.volumeAvailableCapacityForImportantUsage ?? 0
        let availableBasic     = Int64(vals.volumeAvailableCapacity ?? 0)
        let available          = availableImportant > 0 ? Int64(availableImportant) : availableBasic
        // Route through the shared helper so an iCloud Drive folder shows "iCloud Drive" rather
        // than the internal volume name (e.g. "User"), matching the label used everywhere else.
        let name               = DestinationManager.shared.volumeDisplayName(for: url) ?? savedName

        return DestinationStatus(id: UUID(), displayName: name,
                                 folderPath: folderPath, rootURL: url,
                                 totalCapacity: Int64(total), availableCapacity: available,
                                 isConnected: true)
    }

    // MARK: - External Sources

    private enum SourcePersistenceKeys {
        static let list = "PhotoVideoBackup.sources"
        static func bookmark(id: String)    -> String { "PhotoVideoBackup.source.\(id)" }
        static func displayName(id: String) -> String { "PhotoVideoBackup.source.\(id).displayName" }
        static func deviceType(id: String)  -> String { "PhotoVideoBackup.source.\(id).deviceType" }
    }

    /// bookmarkData must be created in the UIDocumentPicker callback while security scope is still active.
    func addExternalSource(url: URL, bookmarkData: Data, customName: String? = nil) {
        _ = url.startAccessingSecurityScopedResource()
        let source = ExternalSource(rootURL: url, customName: customName)
        guard !externalSources.contains(where: { $0.rootURL == source.rootURL }) else { return }
        externalSources.removeAll { !$0.isAvailable && $0.displayName == source.displayName }
        externalSources.append(source)
        let k  = source.id.uuidString
        let ud = UserDefaults.standard
        ud.set(bookmarkData,              forKey: SourcePersistenceKeys.bookmark(id: k))
        ud.set(source.displayName,        forKey: SourcePersistenceKeys.displayName(id: k))
        ud.set(source.deviceType.rawValue, forKey: SourcePersistenceKeys.deviceType(id: k))
        var list = ud.stringArray(forKey: SourcePersistenceKeys.list) ?? []
        if !list.contains(k) { list.append(k); ud.set(list, forKey: SourcePersistenceKeys.list) }
    }

    /// Re-authorizes an offline source after the SD card has been ejected and reinserted.
    func reconnectSource(id: UUID, url: URL, bookmarkData: Data) {
        guard let index = externalSources.firstIndex(where: { $0.id == id }) else { return }
        _ = url.startAccessingSecurityScopedResource()
        let old = externalSources[index]
        externalSources[index] = ExternalSource(id: old.id, rootURL: url,
                                                savedDisplayName: old.displayName,
                                                savedDeviceType: old.deviceType)
        let k  = id.uuidString
        let ud = UserDefaults.standard
        ud.set(bookmarkData, forKey: SourcePersistenceKeys.bookmark(id: k))
    }

    func removeExternalSource(id: UUID) {
        if let source = externalSources.first(where: { $0.id == id }) {
            source.rootURL?.stopAccessingSecurityScopedResource()
        }
        externalSources.removeAll { $0.id == id }
        unpersistSource(id: id)
    }

    private func unpersistSource(id: UUID) {
        let k  = id.uuidString
        let ud = UserDefaults.standard
        ud.removeObject(forKey: SourcePersistenceKeys.bookmark(id: k))
        ud.removeObject(forKey: SourcePersistenceKeys.displayName(id: k))
        ud.removeObject(forKey: SourcePersistenceKeys.deviceType(id: k))
        var list = ud.stringArray(forKey: SourcePersistenceKeys.list) ?? []
        list.removeAll { $0 == k }
        ud.set(list, forKey: SourcePersistenceKeys.list)
    }

    /// Re-tries bookmark resolution for sources that failed to load (e.g. iOS hadn't finished
    /// mounting the volume yet, or the card was reinserted). Called automatically on refresh
    /// and on app foreground transitions. Falls through silently if the bookmark is genuinely
    /// invalidated — the "Reconnect" button handles that case.
    func retryOfflineSources() {
        let ud = UserDefaults.standard
        for (index, source) in externalSources.enumerated() where !source.isAvailable {
            let idStr = source.id.uuidString
            guard let bookmarkData = ud.data(forKey: SourcePersistenceKeys.bookmark(id: idStr)) else { continue }
            var isStale = false
            guard let url = try? URL(
                resolvingBookmarkData: bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) else { continue }
            if isStale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                ud.set(fresh, forKey: SourcePersistenceKeys.bookmark(id: idStr))
            }
            _ = url.startAccessingSecurityScopedResource()
            externalSources[index] = ExternalSource(id: source.id, rootURL: url,
                                                    savedDisplayName: source.displayName,
                                                    savedDeviceType: source.deviceType)
        }
    }

    func loadPersistedSources() {
        let ud = UserDefaults.standard
        guard let list = ud.stringArray(forKey: SourcePersistenceKeys.list) else { return }
        for idStr in list {
            guard let bookmarkData = ud.data(forKey: SourcePersistenceKeys.bookmark(id: idStr)),
                  let id = UUID(uuidString: idStr) else { continue }
            guard !externalSources.contains(where: { $0.id == id }) else { continue }
            var isStale = false
            let url = try? URL(
                resolvingBookmarkData: bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            if let url {
                if isStale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                    ud.set(fresh, forKey: SourcePersistenceKeys.bookmark(id: idStr))
                }
                _ = url.startAccessingSecurityScopedResource()
            }
            let name       = ud.string(forKey: SourcePersistenceKeys.displayName(id: idStr))
                          ?? url?.lastPathComponent
                          ?? idStr
            let rawType    = ud.string(forKey: SourcePersistenceKeys.deviceType(id: idStr)) ?? ""
            let deviceType = DeviceType(rawValue: rawType) ?? .generic
            // Always append — offline sources (url == nil) show as "Not connected" in the UI.
            externalSources.append(ExternalSource(id: id, rootURL: url, savedDisplayName: name, savedDeviceType: deviceType))
        }
    }

    // MARK: - Sessions

    func refreshSessions() {
        sessions = (try? IndexStore.shared.allSessions()) ?? []
    }

    func clearHistory() {
        try? IndexStore.shared.clearHistory()
        sessions = []
        lastCompletedSession = nil
        completedSessionID   = nil
    }

    // MARK: - Profiles

    /// What a profile hands to the engines: its resolved local folders, and whether the NAS is part of it.
    struct ProfileRun {
        let name: String
        let localURLs: [URL]
        /// The profile's servers (NAS, WebDAV…) with their passwords, in order.
        let servers: [(connection: ServerConnection, password: String)]
        /// The profile's own folder structure, naming, limits and extensions.
        let settings: RunSettings
        var includeServers: Bool { !servers.isEmpty }
    }

    /// Connection state of a profile's destinations, for its card: every folder reachable (and the
    /// NAS configured when the profile uses it).
    struct ProfileConnection: Equatable {
        var isConnected: Bool
        /// Human-readable destinations, e.g. "TravelSSD / Backup", "NAS".
        var destinationNames: [String]
        /// Free space of the fullest connected folder, and how full it is — nil when no folder is connected.
        var freeBytes: Int64? = nil
        var usedFraction: Double? = nil
        /// The first folder that cannot be reached: *Reconnect* offers to choose it again.
        var disconnectedFolderKey: String? = nil
        /// True when one of the folders is in iCloud Drive: the card then shows a cloud pictogram
        /// instead of a drive (detected from the folder, not from the template).
        var hasCloudFolder = false
    }

    func connection(of profile: BackupProfile) -> ProfileConnection {
        let dm = DestinationManager.shared
        var names: [String] = []
        var connected = true
        var free: Int64? = nil
        var used: Double? = nil
        var missingKey: String? = nil
        var cloud = false
        for key in profile.folderKeys {
            let saved = UserDefaults.standard.string(forKey: key + ".displayName") ?? ""
            let folder = dm.folderName(forKey: key)
            guard let url = dm.resolveBookmark(forKey: key) else {
                connected = false
                missingKey = missingKey ?? key
                names.append(saved.isEmpty ? folder : saved)
                continue
            }
            let granted = url.startAccessingSecurityScopedResource()
            if ICloudEvictionManager.isUbiquitous(url) { cloud = true }
            if granted { url.stopAccessingSecurityScopedResource() }
            let status = destinationStatus(for: url, folderPath: folder, savedName: saved)
            if !status.isConnected { connected = false; missingKey = missingKey ?? key }
            else {
                if free == nil || status.availableCapacity < (free ?? .max) { free = status.availableCapacity }
                if used == nil || status.usedFraction > (used ?? 0) { used = status.usedFraction }
            }
            names.append(status.displayName.isEmpty ? url.lastPathComponent : status.displayName)
        }
        for server in profile.servers {
            if server.connection.isComplete { names.append(server.connection.label) }
            else { connected = false; names.append(String(localized: "Server")) }
        }
        return ProfileConnection(isConnected: connected, destinationNames: names,
                                 freeBytes: free, usedFraction: used, disconnectedFolderKey: missingKey,
                                 hasCloudFolder: cloud)
    }

    /// Runs a profile with the existing engines: same scan, same copy, same dedup, same reports —
    /// only the destinations come from the profile instead of the two global slots.
    func runProfile(_ profile: BackupProfile) async {
        guard !isRunning else { return }
        // Free: the first backup only (see ProfileStore.isAllowed) — enforced here too, not only in the UI.
        let index = ProfileStore.shared.profiles.firstIndex { $0.id == profile.id } ?? 0
        guard ProfileStore.isAllowed(index: index, isPremium: StoreManager.shared.isPremium) else {
            backupError = String(localized: "This backup needs the Pro upgrade.")
            return
        }
        // A NAS or a second destination is Pro. Refuse with a message rather than silently
        // dropping the extra destination and running a backup the user thinks is doubled.
        if !StoreManager.shared.isPremium && (profile.usesServer || profile.destinations.count > 1) {
            backupError = String(localized: "This backup needs the Pro upgrade.")
            return
        }
        // "Only run on power": the phone must be charging (power bank on the hub, or a charger).
        if let own = profile.settings, !PowerRequirement.isSatisfiedNow(required: own.requirePower) {
            backupError = String(localized: "This backup only runs on power. Connect a power bank or a charger (through the hub) and try again.")
            return
        }
        let dm = DestinationManager.shared
        let urls = profile.folderKeys.compactMap { dm.resolveBookmark(forKey: $0) }
        guard urls.count == profile.folderKeys.count else {
            backupError = String(localized: "A destination of this backup is not connected.")
            return
        }
        // Each server of the backup: its typed connection and the password from the Keychain.
        var servers: [(connection: ServerConnection, password: String)] = []
        for server in profile.servers {
            guard server.connection.isComplete else {
                backupError = String(localized: "A server of this backup is not set up.")
                return
            }
            servers.append((server.connection, KeychainStore.get(account: server.passwordAccount ?? "") ?? ""))
        }
        let run = ProfileRun(name: profile.name, localURLs: urls, servers: servers, settings: profile.runSettings)
        switch profile.source {
        case .photos:
            await requestPhotosBackup(run: run)
        case .external(let id):
            guard let source = externalSources.first(where: { $0.id == id }) else {
                backupError = String(localized: "This source is no longer available.")
                return
            }
            await requestExternalBackup(from: source, run: run)
        }
    }

    // MARK: - iCloud Drive warning

    /// Below this much free space a Photos backup to iCloud Drive is warned about first.
    nonisolated static let iCloudWarningThreshold: Int64 = 10 * 1024 * 1024 * 1024   // 10 GB

    /// Pure decision, unit-tested. iCloud Drive is a slow, indirect destination: every file is
    /// written on the iPhone first and iOS uploads it when it chooses, so with little free space (or
    /// an almost full iCloud account) the backup crawls or stops. Warn only when there is something
    /// to warn about: an iCloud destination and a free space that could not absorb the pending
    /// copies. An unreadable free space never warns.
    nonisolated static func shouldWarnAboutICloud(hasICloudDestination: Bool, freeBytes: Int64?) -> Bool {
        guard hasICloudDestination, let freeBytes else { return false }
        return freeBytes < iCloudWarningThreshold
    }

    /// Entry point of the Photos backup button: asks for a confirmation when the destination is
    /// iCloud Drive on a nearly full iPhone, otherwise starts straight away.
    func requestPhotosBackup(run: ProfileRun? = nil) async {
        guard !isRunning else { return }
        let urls = run?.localURLs ?? DestinationManager.shared.resolvedDestinations()
        let accessed = urls.filter { $0.startAccessingSecurityScopedResource() }
        let hasICloud = urls.contains { ICloudEvictionManager.isUbiquitous($0) }
        accessed.forEach { $0.stopAccessingSecurityScopedResource() }
        let free = DiskSpacePreflight.availableDeviceBytes()
        if Self.shouldWarnAboutICloud(hasICloudDestination: hasICloud, freeBytes: free), let free {
            iCloudWarningFreeBytes = free
            pendingRun = run
            return
        }
        await startBackup(run: run)
    }

    /// Same entry point for a camera card / drive: the iCloud Drive warning applies whenever the
    /// destination is an iCloud folder, whatever the source.
    func requestExternalBackup(from source: ExternalSource, run: ProfileRun? = nil) async {
        guard !isRunning else { return }
        let urls = run?.localURLs ?? DestinationManager.shared.resolvedDestinations()
        let accessed = urls.filter { $0.startAccessingSecurityScopedResource() }
        let hasICloud = urls.contains { ICloudEvictionManager.isUbiquitous($0) }
        accessed.forEach { $0.stopAccessingSecurityScopedResource() }
        let free = DiskSpacePreflight.availableDeviceBytes()
        if Self.shouldWarnAboutICloud(hasICloudDestination: hasICloud, freeBytes: free), let free {
            iCloudWarningFreeBytes = free
            pendingRun = run
            pendingSource = source
            return
        }
        await startBackup(from: source, run: run)
    }

    /// The user confirmed the iCloud warning: start the backup that was waiting.
    func confirmICloudWarning() {
        let run = pendingRun
        let source = pendingSource
        pendingRun = nil
        pendingSource = nil
        iCloudWarningFreeBytes = nil
        Task {
            if let source { await startBackup(from: source, run: run) }
            else { await startBackup(run: run) }
        }
    }

    func cancelICloudWarning() {
        pendingRun = nil
        pendingSource = nil
        iCloudWarningFreeBytes = nil
    }

    // MARK: - Start Backup: Photos Library

    func startBackup(run: ProfileRun? = nil) async {
        guard !isRunning else { return }
        // Folder structure, naming, limits and extensions: the profile's, or the global settings.
        let runSettings = run?.settings ?? RunSettings.global()

        // Fail-fast (D): a missing device name is a synchronous precondition — check it BEFORE
        // committing to a run, so it never costs a full library scan to surface the error.
        let rawName = UserDefaults.standard.string(forKey: "deviceName")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !rawName.isEmpty else {
            backupError = String(localized: "Please set a device name in Settings before starting a backup.")
            return
        }

        // Acknowledge the tap immediately: the progress card appears now, before any await.
        beginRun(phase: .preparing)

        var destinations = run?.localURLs ?? DestinationManager.shared.resolvedDestinations()

        // Enforce premium gate at runtime: limit to 1 local destination for free users
        if destinations.count > 1 && !StoreManager.shared.isPremium {
            destinations = [destinations[0]]
        }

        // Call startAccessingSecurityScopedResource() on every destination for side effects
        // (activates the sandbox extension), but keep ALL destinations regardless of return value.
        // On iOS, the method can return false for a valid external volume when the sandbox
        // extension is already embedded in the bookmark — filtering on the return value would
        // silently drop a connected SSD. Actual write failures are caught by the copy engine.
        destinations.forEach { url in
            let granted = url.startAccessingSecurityScopedResource()
            if !granted {
                DiagnosticLog.write("[SCOPE_WARN] startAccessingSecurityScopedResource returned false for \(url.lastPathComponent) — keeping destination anyway")
            }
        }
        let accessed = destinations
        defer { accessed.forEach { $0.stopAccessingSecurityScopedResource() } }

        // Build the target set: local volumes + the NAS (Pro) if configured and reachable.
        let targets = await resolvedTargets(localURLs: accessed, run: run)
        guard !targets.isEmpty else {
            abortRun(String(localized: "No backup destination is configured or connected."))
            return
        }
        currentBackupUsesNAS = targets.contains { $0.isRemote }
        currentDestinationNames = targets.map(\.displayName)

        backupPhase = .scanning(found: 0)
        let photosLimited = GalleryAccess.isLimited
        DiagnosticLog.write("[SCAN_START] source=Photos\(run.map { " profile=\"\($0.name)\"" } ?? "")")
        let scanner = PHLibraryScanner()
        let items: [PHMediaItem]
        do {
            items = try await scanner.scan { [weak self] found in
                Task { @MainActor in self?.applyScanCount(found) }
            }
        } catch {
            DiagnosticLog.write("[SCAN_ERROR] Photos: \(error.localizedDescription)")
            abortRun(error.localizedDescription)
            return
        }

        guard !items.isEmpty else {
            abortRun(String(localized: "No files found in the photo library."))
            return
        }

        // PHBackupEngine only stages a copy in temporaryDirectory for a NAS-*only* session: with a
        // local destination it streams to that destination and the SMB upload reads from it. So a
        // staging copy is charged only when every target is remote.
        if let message = diskSpaceError(smallestFileBytes: items.map(\.fileSize).min() ?? 0,
                                        targets: targets,
                                        usesStagingCopy: targets.allSatisfy(\.isRemote)) {
            abortRun(message)
            return
        }

        // `rawName` was validated up front (fail-fast); just derive the sanitized folder name.
        let deviceName = rawName
            .components(separatedBy: CharacterSet(charactersIn: "/:\\"))
            .joined(separator: "_")

        let session = BackupSession(
            sources: ["photos-library://local"],
            destinations: targets.map(\.rootIdentifier),
            incompleteMirror: Self.isIncompleteMirror(reached: targets.count, expected: run.map { $0.localURLs.count + $0.servers.count } ?? 1),
            sourceDisplayName: rawName,
            folderOrganizationRaw: runSettings.organization.rawValue,
            destinationDisplayNames: targets.map(\.displayName)
        )
        try? IndexStore.shared.insert(session)

        let fileLimit = runSettings.fileLimit
        backupPhase = .copying
        DiagnosticLog.write("[BACKUP_START] source=Photos files=\(items.count) dest=\(targets.count) device=\"\(deviceName)\" \(DiagnosticLog.memoryTag)")
        let stream = await libraryEngine.run(
            items: items,
            destinations: targets,
            session: session,
            deviceName: deviceName,
            fileLimit: fileLimit,
            settings: runSettings
        )
        for await progress in stream {
            currentProgress = progress
            updateSpeedEstimate(progress)
        }

        let result = await libraryEngine.engineResult
        DiagnosticLog.write("[BACKUP_END] copied=\(result.copiedCount) skipped=\(result.skippedCount) failed=\(result.failedCount) limited=\(result.wasLimited) \(DiagnosticLog.memoryTag)")
        finishSession(session, sourceName: deviceName, result: result, limitedAccess: photosLimited)
    }

    // MARK: - Start Backup: External Source (SD card, USB drive…)

    func startBackup(from source: ExternalSource, run: ProfileRun? = nil) async {
        guard !isRunning else { return }
        // Folder structure, naming, limits and extensions: the profile's, or the global settings.
        let runSettings = run?.settings ?? RunSettings.global()

        guard let sourceURL = source.rootURL else {
            backupError = String(localized: "\"\(source.displayName)\" is not connected. Reconnect the SD card and try again.")
            return
        }

        // Enforce premium gate at runtime: external sources require Pro
        guard StoreManager.shared.isPremium else {
            backupError = String(localized: "External source backup requires the Pro upgrade.")
            return
        }

        // Acknowledge the tap immediately: the progress card appears now, before any await.
        beginRun(phase: .preparing)

        var destinations = run?.localURLs ?? DestinationManager.shared.resolvedDestinations()

        // Enforce premium gate at runtime: limit to 1 local destination for free users (safety net)
        if destinations.count > 1 && !StoreManager.shared.isPremium {
            destinations = [destinations[0]]
        }

        // Call startAccessingSecurityScopedResource() on every destination for side effects
        // (activates the sandbox extension), but keep ALL destinations regardless of return value.
        // On iOS, the method can return false for a valid external volume when the sandbox
        // extension is already embedded in the bookmark — filtering on the return value would
        // silently drop a connected SSD. Actual write failures are caught by the copy engine.
        destinations.forEach { url in
            let granted = url.startAccessingSecurityScopedResource()
            if !granted {
                DiagnosticLog.write("[SCOPE_WARN] startAccessingSecurityScopedResource returned false for \(url.lastPathComponent) — keeping destination anyway")
            }
        }
        let accessed = destinations
        defer { accessed.forEach { $0.stopAccessingSecurityScopedResource() } }

        // Build the target set: local volumes + the NAS (Pro) if configured and reachable.
        let targets = await resolvedTargets(localURLs: accessed, run: run)
        guard !targets.isEmpty else {
            abortRun(String(localized: "No backup destination is configured or connected."))
            return
        }
        currentBackupUsesNAS = targets.contains { $0.isRemote }
        currentDestinationNames = targets.map(\.displayName)

        backupPhase = .scanning(found: 0)
        DiagnosticLog.write("[SCAN_START] source=\"\(source.displayName)\" type=\(source.deviceType.rawValue)\(run.map { " profile=\"\($0.name)\"" } ?? "")")
        let scanner = MediaScanner(extraExtensions: runSettings.extraExtensions)
        let files: [MediaFile]
        do {
            files = try await scanner.scan(root: sourceURL, deviceType: source.deviceType) { [weak self] found in
                Task { @MainActor in self?.applyScanCount(found) }
            }
        } catch {
            DiagnosticLog.write("[SCAN_ERROR] \(source.displayName): \(error.localizedDescription)")
            abortRun(error.localizedDescription)
            return
        }

        guard !files.isEmpty else {
            abortRun(String(localized: "No media files found in \(source.displayName)."))
            return
        }

        // FileCopyEngine streams straight from the source file — no staging copy on the device.
        // Device space is only at stake for a destination that lives on the device volume.
        if let message = diskSpaceError(smallestFileBytes: files.map(\.size).min() ?? 0,
                                        targets: targets,
                                        usesStagingCopy: false) {
            abortRun(message)
            return
        }

        let deviceFolder = source.displayName
            .components(separatedBy: CharacterSet(charactersIn: "/:\\"))
            .joined(separator: "_")

        let session = BackupSession(
            sources: [sourceURL.path],
            destinations: targets.map(\.rootIdentifier),
            incompleteMirror: Self.isIncompleteMirror(reached: targets.count, expected: run.map { $0.localURLs.count + $0.servers.count } ?? 1),
            sourceDisplayName: source.displayName,
            folderOrganizationRaw: runSettings.organization.rawValue,
            destinationDisplayNames: targets.map(\.displayName)
        )
        try? IndexStore.shared.insert(session)

        let fileLimit = runSettings.fileLimit
        backupPhase = .copying
        DiagnosticLog.write("[BACKUP_START] source=\"\(source.displayName)\" files=\(files.count) dest=\(targets.count) device=\"\(deviceFolder)\" \(DiagnosticLog.memoryTag)")
        let stream = await fileEngine.run(
            files: files,
            sourceDevice: deviceFolder,
            destinations: targets,
            session: session,
            fileLimit: fileLimit,
            settings: runSettings
        )
        for await progress in stream {
            currentProgress = progress
            updateSpeedEstimate(progress)
        }

        let result = await fileEngine.engineResult
        DiagnosticLog.write("[BACKUP_END] copied=\(result.copiedCount) skipped=\(result.skippedCount) failed=\(result.failedCount) limited=\(result.wasLimited) \(DiagnosticLog.memoryTag)")
        finishSession(session, sourceName: source.displayName, result: result)
    }

    // MARK: - Shared finish logic

    /// Pure classifier for the session's overall status.
    ///
    /// `.failed` means *nothing at all* is backed up by this run: no file copied **and none already
    /// present** (skipped). A re-run that skips 409 files and fails 1 is not a failed backup — the
    /// field report showed "all files failed" for exactly that — so it ends `.completed` (with
    /// errors, listed in the Report) or `.partial` when something interrupted the run.
    nonisolated static func sessionStatus(copied: Int, skipped: Int, failed: Int,
                                          interrupted: Bool) -> SessionStatus {
        if copied == 0 && skipped == 0 && failed > 0 { return .failed }
        return interrupted ? .partial : .completed
    }

    /// Pure classifier for why a `.partial` session ended, so user-facing text names the real cause.
    /// Precedence: cancellation (the user asked to stop) → disconnection → file limit. This exists as
    /// a standalone function so it can be unit-tested (`PartialReasonTests`) — the field bug it guards
    /// was a disconnection at file 149 being reported as "file limit reached". Callers pass this only
    /// for a `.partial` outcome; for a completed/failed run the reason is `.none`.
    /// A mirror is incomplete only when the backup planned more destinations than it could reach (an
    /// unplugged second drive, a NAS that did not answer). A single-destination backup — the normal case
    /// of a profile — is not a mirror at all: it used to be flagged "Incomplete mirror" every time.
    nonisolated static func isIncompleteMirror(reached: Int, expected: Int) -> Bool {
        expected > 1 && reached < expected
    }

    nonisolated static func partialReason(wasCancelled: Bool, disconnectedCount: Int, wasLimited: Bool,
                                          wasLowSpace: Bool = false,
                                          destinationErrorCount: Int = 0,
                                          wasICloudFull: Bool = false) -> PartialReason {
        if wasCancelled            { return .cancelled }
        if wasICloudFull           { return .iCloudFull }
        if wasLowSpace             { return .lowSpace }
        if disconnectedCount > 0   { return .disconnected }
        if destinationErrorCount > 0 { return .destinationError }
        if wasLimited              { return .fileLimit }
        return .none
    }

    private static func resolvedFileLimit() -> Int? {
        let raw = UserDefaults.standard.integer(forKey: "backupFileLimit")
        return raw > 0 ? raw : nil
    }

    /// Commit to a run: flips `isRunning` and the initial phase **synchronously**, so the progress
    /// card appears on the same main-actor tick as the button tap — before any network/scan await.
    private func beginRun(phase: BackupPhase) {
        isRunning       = true
        backupPhase     = phase
        currentProgress = nil
        backupError     = nil
        resetSpeedTracking()
        backupStartDate = Date()
        beginBackgroundExecution()
    }

    /// Applies a throttled live scan count. Ignored once the run has moved past scanning (a late
    /// callback `Task` must never flip the header back to "Analyzing…" over `.copying` or a
    /// finished run).
    private func applyScanCount(_ found: Int) {
        switch backupPhase {
        case .preparing, .scanning: backupPhase = .scanning(found: found)
        default: break
        }
    }

    /// Unwind a committed run that failed before the engine started (no destination, scan error,
    /// too little space…). Mirrors the teardown `finishSession` does on the success path.
    private func abortRun(_ message: String?) {
        if let message { backupError = message }
        isRunning            = false
        backupPhase          = nil
        currentProgress      = nil
        currentBackupUsesNAS = false
        currentDestinationNames = []
        endBackgroundExecution()
    }

    private func finishSession(_ session: BackupSession, sourceName: String, result: EngineResult,
                               limitedAccess: Bool = false) {
        isCancelling = false
        let runDestinationNames = currentDestinationNames
        currentBackupUsesNAS = false
        currentDestinationNames = []
        if result.wasCancelled {
            DiagnosticLog.write("[BACKUP_CANCEL] session stopped by user — copied=\(result.copiedCount)")
        }
        if result.disconnectedCount > 0 {
            DiagnosticLog.write("[DISC_ERROR] session ended with \(result.disconnectedCount) disconnection(s)")
            refreshDestinationStatuses()
        }
        let sessionStatus = Self.sessionStatus(
            copied: result.copiedCount, skipped: result.skippedCount, failed: result.failedCount,
            interrupted: result.wasLimited || result.disconnectedCount > 0
                || result.wasCancelled || result.wasLowSpace || result.destinationErrorCount > 0
                || result.wasICloudFull)

        // Which of the three partial causes actually fired. Only meaningful for a `.partial`
        // session; the notification and Report must say the right thing (a disconnection is not
        // "file limit reached").
        let partialReason = sessionStatus == .partial
            ? Self.partialReason(wasCancelled: result.wasCancelled,
                                 disconnectedCount: result.disconnectedCount,
                                 wasLimited: result.wasLimited,
                                 wasLowSpace: result.wasLowSpace,
                                 destinationErrorCount: result.destinationErrorCount,
                                 wasICloudFull: result.wasICloudFull)
            : .none

        try? IndexStore.shared.complete(session, status: sessionStatus, partialReason: partialReason)
        Task { try? await ReportBuilder.shared.generate(for: session) }

        lastCompletedSession = session
        completedSessionID   = session.id

        completionBanner = CompletionBanner(
            status: sessionStatus,
            partialReason: partialReason,
            copiedCount:  result.copiedCount,
            skippedCount: result.skippedCount,
            failedCount:  result.failedCount,
            totalBytesCopied: result.totalBytesCopied,
            durationSeconds: (session.completedAt ?? Date()).timeIntervalSince(session.startedAt),
            sourceName: sourceName,
            verifiedCount: result.verifiedCount,
            destinationNames: runDestinationNames,
            limitedAccess: limitedAccess
        )

        isRunning       = false
        backupPhase     = nil
        currentProgress = nil
        resetSpeedTracking()
        endBackgroundExecution()
        if let banner = completionBanner { sendCompletionNotification(banner) }
        if sessionStatus == .completed { considerRequestingReview(copiedCount: result.copiedCount) }
        refreshSessions()
        refreshDestinationStatuses()
    }
}
