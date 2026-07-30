import SwiftUI
import SwiftData
import AppKit
import OSLog

private let storageLogger = Logger(subsystem: "com.claudewatch.app", category: "storage")

@main
struct ClaudeWatchApp: App {
    let modelContainer: ModelContainer
    let pollingService: PollingService
    let storageMode: StorageMode

    init() {
        // A unit-test bundle is hosted by this same app, so `init` runs during tests too. It must
        // stay inert there: opening the real store while the user's copy is running would fight it
        // for the SQLite lock, and a stray poll would write to their actual history. Tests drive
        // PollingService themselves against a container they own.
        if Self.isRunningTests {
            let schema = Self.makeSchema()
            let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
            let container = try! ModelContainer(for: schema, configurations: config)
            self.modelContainer = container
            self.storageMode = .ephemeral
            self.pollingService = PollingService(
                ccUsageService: CCUsageService(),
                modelContainer: container,
                snapshotsEnabled: false
            )
            return
        }

        // Exit early if another instance already owns the store, before opening a
        // second SQLite connection that would surface as "database is locked".
        Self.enforceSingleInstance()

        let (container, storageMode) = Self.makeContainer()
        self.modelContainer = container
        self.storageMode = storageMode

        let polling = PollingService(
            ccUsageService: CCUsageService(),
            modelContainer: container
        )
        self.pollingService = polling

        // Start polling on app launch
        Task { @MainActor in
            polling.startPolling()
        }
    }

    // MARK: - Storage Setup

    private static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    private static func makeSchema() -> Schema {
        Schema([
            DailyUsage.self, ModelUsage.self, SessionUsage.self, HourlyUsage.self,
            ParsedFileCursor.self, SeenMessageKey.self,
        ])
    }

    /// Terminates this process if another instance of the app is already running.
    ///
    /// As an `LSUIElement` menu-bar agent the app can easily be launched twice (during
    /// development, or by the user). Two processes opening the same SQLite store produce
    /// "database is locked" write failures, so we bail out before creating the container.
    private static func enforceSingleInstance() {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        // The current process counts as one; >1 means a sibling already holds the store.
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).count > 1 {
            exit(0)
        }
    }

    /// Builds the SwiftData container against an app-owned store URL with graceful recovery.
    ///
    /// Failure modes (incompatible schema after a model change, a corrupt/partial store
    /// after a force-quit, an unreadable WAL/SHM sidecar) previously crashed the app at
    /// launch via `try!` — invisible for a menu-bar agent. Recovery must be non-destructive:
    /// Claude Code deletes session logs after `cleanupPeriodDays`, so this store is the only
    /// record of usage older than that window and an unreadable store cannot simply be
    /// rebuilt from `~/.claude`. We therefore move it aside (recoverable) rather than delete
    /// it. If a fresh store also fails we fall back to an in-memory one so the app still
    /// launches and shows live data (just without cross-launch persistence).
    private static func makeContainer() -> (ModelContainer, StorageMode) {
        let schema = makeSchema()
        let storeURL = AppConstants.storeURL
        try? FileManager.default.createDirectory(
            at: AppConstants.storeDirectory,
            withIntermediateDirectories: true
        )
        let config = ModelConfiguration(schema: schema, url: storeURL)

        do {
            return (try ModelContainer(for: schema, configurations: config), .persistent)
        } catch {
            let archivedName = archiveStoreFiles(at: storeURL)
            storageLogger.error(
                "Store open failed: \(error.localizedDescription, privacy: .public). Moved aside as \(archivedName, privacy: .public) and starting an empty store. Recent days re-derive from ~/.claude; anything older survives only in the archived file."
            )
            do {
                return (try ModelContainer(for: schema, configurations: config), .recovered(archivedName: archivedName))
            } catch {
                storageLogger.error(
                    "Store rebuild failed: \(error.localizedDescription, privacy: .public). Falling back to in-memory store (no persistence this session)."
                )
                let memoryConfig = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
                return (try! ModelContainer(for: schema, configurations: memoryConfig), .ephemeral)
            }
        }
    }

    /// Moves the SwiftData SQLite store and its WAL/SHM sidecars aside, returning the new basename.
    ///
    /// SwiftData names the sidecars by suffixing the store's *last path component*
    /// (`ClaudeWatch.store-wal`, `ClaudeWatch.store-shm`) — a hyphen suffix, not a second
    /// path extension — so they are built by string-appending, not `appendingPathExtension`.
    ///
    /// They are renamed, never deleted. An unreadable store still holds the only copy of every
    /// day older than Claude Code's log-retention window, and "unreadable to SwiftData" is a long
    /// way from "unrecoverable" — a schema mismatch or a torn WAL leaves the rows perfectly
    /// extractable by hand. Deleting here would turn a recoverable fault into permanent loss.
    private static func archiveStoreFiles(at storeURL: URL) -> String {
        let directory = storeURL.deletingLastPathComponent()
        let name = storeURL.lastPathComponent
        let stamp = Int(Date().timeIntervalSince1970)
        let archivedName = "\(name).unreadable-\(stamp)"
        let fileManager = FileManager.default
        for suffix in ["", "-wal", "-shm"] {
            try? fileManager.moveItem(
                at: directory.appending(path: name + suffix),
                to: directory.appending(path: archivedName + suffix)
            )
        }
        return archivedName
    }

    var body: some Scene {
        MenuBarExtra("Claude Watch", systemImage: "chart.bar.fill") {
            MenuBarPopoverView(pollingService: pollingService, storageMode: storageMode)
                .modelContainer(modelContainer)
        }
        .menuBarExtraStyle(.window)

        Window("Claude Watch", id: AppConstants.detailWindowID) {
            DetailWindowView(pollingService: pollingService)
                .modelContainer(modelContainer)
                .frame(minWidth: 700, minHeight: 500)
        }
        .defaultSize(width: 900, height: 650)

        Settings {
            SettingsView(pollingService: pollingService)
                .modelContainer(modelContainer)
        }
    }
}
