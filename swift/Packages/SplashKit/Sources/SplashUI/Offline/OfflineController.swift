import Foundation
import SplashCore
import SplashOffline
import KomgaAPI
import Observation

/// What the offline UI needs from the composition root (mode switching lives there because it swaps the
/// active `KomgaApi`).
@MainActor
public protocol OfflineModeSwitching: AnyObject {
    var isOfflineMode: Bool { get }
    /// Users with downloaded content (Kotlin `offlineIsAvailable` / `offlineUser`).
    func offlineUsers() async -> [OfflineUserChoice]
    /// Series that have at least one downloaded book, read from the *offline* store regardless of the
    /// current mode — the Downloads tab shows the same shelf whether the app is online or not.
    func downloadedSeries() async throws -> [KomgaSeries]
    /// [NUEVO] Which library each known series belongs to, **unfiltered**.
    ///
    /// `BookDownload` records a book and (once metadata arrives) a series, but no library — so a download
    /// from a hidden *library* could not otherwise be recognised. This must stay unfiltered: it is the map
    /// used to decide what to hide, so filtering it would make hidden libraries unresolvable and leak them.
    func seriesLibraries() async -> [KomgaSeriesId: KomgaLibraryId]
    func goOffline(as userId: KomgaUserId) async throws
    func goOnline() async throws
}

public struct OfflineUserChoice: Identifiable, Hashable, Sendable {
    public let id: KomgaUserId
    public let email: String
    public let serverURL: String?

    public init(id: KomgaUserId, email: String, serverURL: String?) {
        self.id = id
        self.email = email
        self.serverURL = serverURL
    }
}

/// UI façade over `OfflineDownloads` (Kotlin: `OfflineTaskEmitter` + `bookDownloadEvents` +
/// `OfflineSettingsRepository` as consumed by screens). Keeps live download state for badges/progress.
@MainActor
@Observable
public final class OfflineController {
    public private(set) var downloads: [KomgaBookId: BookDownload] = [:]
    public private(set) var downloadedBytes: Int64 = 0
    public private(set) var lastError: String?
    public var wifiOnly: Bool {
        didSet { onWifiOnlyChange(wifiOnly) }
    }

    public let access: any PremiumAccessPolicy
    private let service: OfflineDownloads
    private let modeSwitch: any OfflineModeSwitching
    private let onWifiOnlyChange: (Bool) -> Void
    private var eventsTask: Task<Void, Never>?

    public init(
        service: OfflineDownloads, modeSwitch: any OfflineModeSwitching, access: any PremiumAccessPolicy,
        wifiOnly: Bool, onWifiOnlyChange: @escaping (Bool) -> Void
    ) {
        self.service = service
        self.modeSwitch = modeSwitch
        self.access = access
        self.wifiOnly = wifiOnly
        self.onWifiOnlyChange = onWifiOnlyChange
    }

    public var isOfflineMode: Bool { modeSwitch.isOfflineMode }

    public func start() {
        guard eventsTask == nil else { return }
        let stream = service.events()
        eventsTask = Task { [weak self] in
            await self?.refresh()
            for await event in stream {
                self?.apply(event)
            }
        }
    }

    /// Series → library, refreshed alongside the downloads so `visible(_:)` below stays synchronous and
    /// usable straight from a SwiftUI body. Empty unless a hidden library makes it necessary.
    public private(set) var seriesLibraries: [KomgaSeriesId: KomgaLibraryId] = [:]

    /// Set by the composition root; nil means privacy is not configured.
    public var hiddenLibrariesExist: (@MainActor () -> Bool)?

    private var needsLibraryResolution: Bool { hiddenLibrariesExist?() ?? false }

    public func refresh() async {
        do {
            let all = try await service.downloads()
            downloads = Dictionary(uniqueKeysWithValues: all.map { ($0.bookId, $0) })
            downloadedBytes = try await service.downloadedBytes()
            // Only needed to recognise a download whose *library* is hidden; a book or series mark is
            // decided from the record itself. Skipping it keeps `refresh()` — which runs after every
            // download action — to a single round-trip for anyone who hides nothing, or hides no library.
            seriesLibraries = needsLibraryResolution ? await modeSwitch.seriesLibraries() : [:]
        } catch {
            if !error.isCancellation { lastError = error.localizedDescription }
        }
    }

    /// Download rows carry the book's **title**, so they leak just as much as a listing does.
    public func visible(_ downloads: [BookDownload], _ filter: HiddenContentFilter) -> [BookDownload] {
        filter.visible(downloads, seriesLibraries: seriesLibraries)
    }

    private func apply(_ event: DownloadEvent) {
        switch event {
        case .bookDownloadProgress(let d), .bookDownloadError(let d):
            downloads[d.bookId] = d
        case .bookDownloadCompleted(let d):
            downloads[d.bookId] = d
            Task { downloadedBytes = (try? await service.downloadedBytes()) ?? downloadedBytes }
        case .bookDownloadCancelled(let id):
            downloads[id] = nil
        }
    }

    public var sortedDownloads: [BookDownload] {
        downloads.values.sorted { $0.createdDate > $1.createdDate }
    }

    public func state(of bookId: KomgaBookId) -> BookDownload? { downloads[bookId] }

    /// Transfers the privacy filter lets through. The Transfers screen and the global bar both read this,
    /// so they always agree.
    public func transfers(_ filter: HiddenContentFilter) -> [BookDownload] { visible(sortedDownloads, filter) }

    /// True when at least one book of the series is downloaded, so the library can mark the series card.
    public func hasDownloadedBooks(of seriesId: KomgaSeriesId) -> Bool {
        downloads.values.contains { $0.status == .complete && $0.seriesId == seriesId }
    }

    public func transferSummary(_ filter: HiddenContentFilter) -> DownloadTransferSummary {
        DownloadTransferSummary(downloads: transfers(filter))
    }

    // MARK: Actions (gated)

    public func download(book id: KomgaBookId) { gated { try await $0.downloadBook(id) } }
    public func download(series id: KomgaSeriesId) { gated { try await $0.downloadSeries(id) } }
    /// [NUEVO] Multi-series selection from the library screen.
    public func download(series ids: [KomgaSeriesId]) { gated { try await $0.downloadSeries(ids) } }
    /// [NUEVO] Whole library, from the library toolbar.
    public func download(library id: KomgaLibraryId) { gated { try await $0.downloadLibrary(id) } }
    /// [NUEVO] Multi-book selection inside a series.
    public func download(books ids: [KomgaBookId]) {
        gated { service in
            for id in ids { try await service.downloadBook(id) }
        }
    }
    public func retry(_ id: KomgaBookId) { gated { try await $0.retry(id) } }

    public func cancel(_ id: KomgaBookId) { run { try await $0.cancel(id) } }
    public func delete(book id: KomgaBookId) {
        run { try await $0.deleteBook(id) }
        downloads[id] = nil
    }
    /// Batch form of `delete(book:)`, so removing several downloads reuses the one-book path.
    public func delete(books ids: [KomgaBookId]) { ids.forEach { delete(book: $0) } }
    public func delete(series id: KomgaSeriesId) { run { try await $0.deleteSeries(id) } }
    public func clearFinished() { run { try await $0.clearFinished() } }

    public func localFileURL(for id: KomgaBookId) async -> URL? {
        try? await service.localFileURL(for: id)
    }

    // MARK: Mode

    public func offlineUsers() async -> [OfflineUserChoice] { await modeSwitch.offlineUsers() }

    public func downloadedSeries() async throws -> [KomgaSeries] { try await modeSwitch.downloadedSeries() }

    public func goOffline(as userId: KomgaUserId) async {
        guard access.isUnlocked else { return access.requestUnlock(for: .offline) }
        do { try await modeSwitch.goOffline(as: userId) } catch { lastError = error.localizedDescription }
    }

    public func goOnline() async {
        do { try await modeSwitch.goOnline() } catch { lastError = error.localizedDescription }
    }

    public func dismissError() { lastError = nil }

    private func gated(_ action: @escaping (OfflineDownloads) async throws -> Void) {
        guard access.isUnlocked else { return access.requestUnlock(for: .offline) }
        run(action)
    }

    private func run(_ action: @escaping (OfflineDownloads) async throws -> Void) {
        let service = self.service
        Task {
            do {
                try await action(service)
                await refresh()
            } catch {
                if !error.isCancellation { lastError = error.localizedDescription }
            }
        }
    }
}
