import Foundation
import KomgaAPI
import Observation
import SplashOffline
#if os(iOS)
import UIKit
#endif

/// Drives the Import screen: runs the import, keeps the report, and turns a report entry into a reader request.
/// Gated by the same purchase as downloads, and unavailable in offline mode because matching needs the server.
@MainActor
@Observable
public final class LocalImportController {
    public private(set) var report = LocalImportReport()
    public private(set) var pendingCount = 0
    public private(set) var pendingBytes: Int64 = 0
    public private(set) var progress: LocalImportService.Progress?
    public private(set) var isRunning = false
    public private(set) var lastError: String?

    public let access: any PremiumAccessPolicy
    private let importer: any LocalImporting
    private let modeSwitch: any OfflineModeSwitching
    private var runTask: Task<Void, Never>?

    public init(importer: any LocalImporting, modeSwitch: any OfflineModeSwitching, access: any PremiumAccessPolicy) {
        self.importer = importer
        self.modeSwitch = modeSwitch
        self.access = access
    }

    /// Offline mode never talks to the server, and matching needs it.
    public var isBlockedByOfflineMode: Bool { modeSwitch.isOfflineMode }

    public func refresh() async {
        do {
            report = try await importer.savedReport()
            let files = try await importer.pendingFiles()
            pendingCount = files.count
            pendingBytes = files.reduce(0) { $0 + $1.sizeBytes }
        } catch {
            lastError = importFailureMessage(for: error)
        }
    }

    public func start() {
        guard access.isUnlocked else { return access.requestUnlock(for: .offline) }
        guard !isRunning, !isBlockedByOfflineMode else { return }
        isRunning = true
        lastError = nil
        setIdleTimerDisabled(true)
        runTask = Task { await run() }
    }

    /// Stops after the file in progress. Files already imported stay imported and are reported.
    public func cancel() {
        runTask?.cancel()
    }

    /// The reader's request for a report entry, or nil when the file has left the Import folder.
    func readRequest(for entry: LocalImportEntry) async -> ReadRequest? {
        guard let file = await importer.localFile(for: entry.relativePath) else { return nil }
        return ReadRequest(book: LocalFileBook.book(for: file), localFile: file)
    }

    private func run() async {
        defer {
            isRunning = false
            progress = nil
            setIdleTimerDisabled(false)
        }
        do {
            report = try await importer.run { [weak self] update in
                Task { @MainActor in self?.progress = update }
            }
        } catch is CancellationError {
            // The importer has saved what it finished; the refresh below shows it.
        } catch {
            lastError = importFailureMessage(for: error)
        }
        await refresh()
    }

    /// A long import is hashing hundreds of gigabytes; the screen must not sleep under it.
    private func setIdleTimerDisabled(_ disabled: Bool) {
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = disabled
        #endif
    }
}
