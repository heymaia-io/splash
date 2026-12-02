import Foundation
import KomgaAPI

/// Lists every non-deleted server book. Komga has no search by hash or path, so matching needs the full list.
public protocol ImportBookCatalog: Sendable {
    func allBooks() async throws -> [KomgaBook]
}

public struct RemoteBookCatalog: ImportBookCatalog {
    private static let pageSize = 500
    private let remote: @Sendable () async throws -> OfflineRemoteContext

    public init(remote: @escaping @Sendable () async throws -> OfflineRemoteContext) {
        self.remote = remote
    }

    public func allBooks() async throws -> [KomgaBook] {
        let api = try await remote().api
        var books: [KomgaBook] = []
        var pageIndex = 0
        while true {
            let page = try await api.bookApi.getBookList(
                search: KomgaBookSearch(condition: .deleted(.isFalse)),
                pageRequest: KomgaPageRequest(pageIndex: pageIndex, size: Self.pageSize))
            books += page.content.map(\.book)
            if page.last { return books }
            pageIndex += 1
        }
    }
}

/// Registers one local file as a downloaded book. Kept behind a protocol so the service can be tested without
/// a server.
public protocol LocalBookRegistrar: Sendable {
    /// Returns the book title for the report.
    func register(bookId: KomgaBookId, from file: URL, hashChecked: Bool) async throws -> String
}

/// Records an imported book as a completed download. The download manager implements it, so imports and
/// downloads share one write path and one event stream.
public protocol ImportedDownloadRecording: Sendable {
    func recordImported(_ download: BookDownload) async throws
}

extension URLSessionDownloadManager: ImportedDownloadRecording {}

public struct BookFileRegistrar: LocalBookRegistrar {
    private let service: BookDownloadService
    private let recorder: any ImportedDownloadRecording

    public init(service: BookDownloadService, recorder: any ImportedDownloadRecording) {
        self.service = service
        self.recorder = recorder
    }

    public func register(bookId: KomgaBookId, from file: URL, hashChecked: Bool) async throws -> String {
        let prepared = try await service.prepare(bookId)
        try await service.importLocal(prepared, from: file, hashChecked: hashChecked)
        let size = prepared.book.sizeBytes
        let title = prepared.book.metadata.title
        try await recorder.recordImported(BookDownload(
            bookId: bookId, status: .complete, totalBytes: size, completedBytes: size,
            bookTitle: title, seriesId: prepared.book.seriesId))
        return title
    }
}

/// What the Import screen needs from the importer. The actor conforms; the UI never sees the concrete type.
public protocol LocalImporting: Sendable {
    func run(onProgress: @escaping @Sendable (LocalImportService.Progress) -> Void) async throws -> LocalImportReport
    func pendingFiles() async throws -> [LocalComicFile]
    func savedReport() async throws -> LocalImportReport
    func localFile(for relativePath: String) async -> LocalComicFile?
}

/// Imports the comics in the Import folder: scan, match against the server, register the matches (moving each
/// file into the download area) and report the rest. Needs the server, so it runs only online. Re-running picks
/// up where it stopped: imported files have left the folder and hashes are cached.
public actor LocalImportService {
    public enum Phase: Equatable, Sendable {
        case scanning, listingServer, hashing, importing
    }

    public struct Progress: Equatable, Sendable {
        public var phase: Phase
        public var completed: Int
        public var total: Int

        public init(phase: Phase, completed: Int, total: Int) {
            self.phase = phase
            self.completed = completed
            self.total = total
        }
    }

    private let scanner: LocalComicScanner
    private let catalog: any ImportBookCatalog
    private let registrar: any LocalBookRegistrar
    private let store: any OfflineDataStore
    private let stateStore: any LocalImportStateStore
    private let hash: @Sendable (URL) throws -> String
    private let now: @Sendable () -> Date

    public init(
        root: URL,
        catalog: any ImportBookCatalog,
        registrar: any LocalBookRegistrar,
        store: any OfflineDataStore,
        stateStore: any LocalImportStateStore,
        hash: @escaping @Sendable (URL) throws -> String = FileHasher.xxh3_128Hex(of:),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        scanner = LocalComicScanner(root: root)
        self.catalog = catalog
        self.registrar = registrar
        self.store = store
        self.stateStore = stateStore
        self.hash = hash
        self.now = now
    }

    /// Throws `CancellationError` when cancelled. The report and hash cache written so far are kept.
    public func run(onProgress: @escaping @Sendable (Progress) -> Void) async throws -> LocalImportReport {
        onProgress(Progress(phase: .scanning, completed: 0, total: 0))
        let files = try scanner.scan()
        var saved = try stateStore.load()
        let present = Set(files.map(\.relativePath))
        saved.report.entries.removeAll { !present.contains($0.relativePath) }
        saved.hashes = saved.hashes.filter { present.contains($0.key) }
        guard !files.isEmpty else {
            try stateStore.save(saved)
            return saved.report
        }

        onProgress(Progress(phase: .listingServer, completed: 0, total: 0))
        let books = try await catalog.allBooks()
        let downloadedIds = try await store.read { repos in Set(try repos.books.findAll().map(\.id)) }
        let titles = Dictionary(books.map { ($0.id, $0.metadata.title) }, uniquingKeysWith: { first, _ in first })

        let sizesOnServer = Set(books.map(\.sizeBytes))
        let hashable = files.filter { sizesOnServer.contains($0.sizeBytes) }.count
        var handled = 0
        let decisions: [(file: LocalComicFile, decision: LocalComicDecision)]
        do {
            decisions = try BookMatcher(books: books, isDownloaded: { downloadedIds.contains($0) }).decide(files) { file in
                handled += 1
                onProgress(Progress(phase: .hashing, completed: handled, total: hashable))
                let modified = Int64(file.modified.timeIntervalSince1970)
                if let cached = saved.hashes[file.relativePath],
                   cached.sizeBytes == file.sizeBytes, cached.modifiedSeconds == modified {
                    return cached.hash
                }
                try Task.checkCancellation()
                let digest = try hash(file.url)
                saved.hashes[file.relativePath] = CachedFileHash(
                    sizeBytes: file.sizeBytes, modifiedSeconds: modified, hash: digest)
                return digest
            }
        } catch {
            try? stateStore.save(saved)
            throw error
        }

        // Files are listed without touching the server or the disk, so a cancelled run still reports them.
        var entries: [LocalImportEntry] = []
        var toRegister: [(file: LocalComicFile, bookId: KomgaBookId)] = []
        for (file, decision) in decisions {
            if case .matched(let bookId) = decision {
                toRegister.append((file, bookId))
            } else if let outcome = Self.outcome(for: decision, titles: titles) {
                entries.append(LocalImportEntry(relativePath: file.relativePath, sizeBytes: file.sizeBytes, outcome: outcome))
            }
        }

        var imported = 0
        for (index, item) in toRegister.enumerated() {
            onProgress(Progress(phase: .importing, completed: index, total: toRegister.count))
            do {
                _ = try await registrar.register(bookId: item.bookId, from: item.file.url, hashChecked: true)
                imported += 1
            } catch {
                if Task.isCancelled {
                    saved.report = LocalImportReport(entries: entries, lastRun: saved.report.lastRun)
                    try? stateStore.save(saved)
                    throw CancellationError()
                }
                entries.append(LocalImportEntry(
                    relativePath: item.file.relativePath, sizeBytes: item.file.sizeBytes,
                    outcome: .failed(message: importFailureMessage(for: error))))
            }
        }

        entries.sort { $0.relativePath < $1.relativePath }
        let summary = LocalImportRunSummary(
            date: now(), imported: imported,
            alreadyDownloaded: entries.count(where: { $0.outcome.isAlreadyDownloaded }),
            duplicates: entries.count(where: { $0.outcome.isDuplicate }),
            unmatched: entries.count(where: { $0.outcome.isUnmatched }),
            failed: entries.count(where: { $0.outcome.isFailed }))
        saved.report = LocalImportReport(entries: entries, lastRun: summary)
        try stateStore.save(saved)
        try? scanner.removeEmptyFolders()
        return saved.report
    }

    /// Files waiting in the Import folder. Does not touch the server.
    public func pendingFiles() throws -> [LocalComicFile] {
        try scanner.scan()
    }

    /// The last report, without entries whose file has since left the Import folder.
    public func savedReport() throws -> LocalImportReport {
        var report = try stateStore.load().report
        report.entries.removeAll { localFile(for: $0.relativePath) == nil }
        return report
    }

    /// The file behind a report entry, or nil when it is no longer in the Import folder.
    public func localFile(for relativePath: String) -> LocalComicFile? {
        let url = scanner.root.appending(path: relativePath)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
              values.isRegularFile == true
        else { return nil }
        return LocalComicFile(
            relativePath: relativePath, url: url, sizeBytes: Int64(values.fileSize ?? 0),
            modified: values.contentModificationDate ?? .distantPast)
    }

    /// Outcome of a decision that does not register a file, or `nil` for a registration (`matched`).
    private static func outcome(for decision: LocalComicDecision, titles: [KomgaBookId: String]) -> LocalImportOutcome? {
        switch decision {
        case .matched:
            nil
        case .alreadyDownloaded(let bookId):
            .alreadyDownloaded(title: titles[bookId] ?? bookId.rawValue)
        case .duplicate(let path):
            .duplicate(of: path)
        case .unmatched(.noServerMatch):
            .unmatched(reason: .noServerMatch)
        case .unmatched(.differentFileOnServer(let bookId)):
            .unmatched(reason: .differentFileOnServer(title: titles[bookId] ?? bookId.rawValue))
        case .failed(let message):
            .failed(message: message)
        }
    }
}

extension LocalImportOutcome {
    var isAlreadyDownloaded: Bool { if case .alreadyDownloaded = self { true } else { false } }
    var isDuplicate: Bool { if case .duplicate = self { true } else { false } }
    var isUnmatched: Bool { if case .unmatched = self { true } else { false } }
    var isFailed: Bool { if case .failed = self { true } else { false } }
}

extension LocalImportService: LocalImporting {}
