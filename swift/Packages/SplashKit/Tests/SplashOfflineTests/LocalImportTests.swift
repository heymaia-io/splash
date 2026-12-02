import Foundation
import KomgaAPI
import Synchronization
import Testing

@testable import SplashOffline

/// Pure matching rules: no disk, no server. The hash is supplied by the test.
@Suite struct BookMatcherTests {
    private let series = Fixtures.series("S1", library: "L1", title: "Series", booksCount: 2)

    private func book(_ id: String, size: Int64, hash: String, name: String = "Book.cbz") -> KomgaBook {
        var book = Fixtures.book(id, series: series, number: 1)
        book.sizeBytes = size
        book.fileHash = hash
        book.url = "/data/Series/\(name)"
        return book
    }

    private func file(_ path: String, size: Int64) -> LocalComicFile {
        LocalComicFile(relativePath: path, url: URL(filePath: "/import/\(path)"), sizeBytes: size, modified: baseDate)
    }

    @Test func matchesByHashCaseInsensitively() throws {
        let matcher = BookMatcher(books: [book("B1", size: 1_000, hash: "abc")], isDownloaded: { _ in false })
        let result = try matcher.decide([file("L1/a.cbz", size: 1_000)]) { _ in "ABC" }
        #expect(result.map(\.decision) == [.matched("B1")])
    }

    @Test func sameSizeButDifferentHashIsReportedAgainstTheServerBook() throws {
        let matcher = BookMatcher(books: [book("B1", size: 1_000, hash: "abc")], isDownloaded: { _ in false })
        let result = try matcher.decide([file("L1/a.cbz", size: 1_000)]) { _ in "def" }
        #expect(result.map(\.decision) == [.unmatched(.differentFileOnServer("B1"))])
    }

    @Test func noServerBookOfThatSizeIsUnmatchedWithoutHashing() throws {
        let hashCalls = Mutex(0)
        let matcher = BookMatcher(books: [book("B1", size: 1_000, hash: "abc")], isDownloaded: { _ in false })
        let result = try matcher.decide([file("L1/x.cbz", size: 7)]) { _ in
            hashCalls.withLock { $0 += 1 }
            return "unused"
        }
        #expect(result.map(\.decision) == [.unmatched(.noServerMatch)])
        #expect(hashCalls.withLock { $0 } == 0)
    }

    @Test func bookWithoutHashIsMatchedByFileName() throws {
        let hashCalls = Mutex(0)
        let matcher = BookMatcher(
            books: [book("B1", size: 1_000, hash: "", name: "Book 1.cbz")], isDownloaded: { _ in false })
        let result = try matcher.decide([file("L1/Book 1.cbz", size: 1_000)]) { _ in
            hashCalls.withLock { $0 += 1 }
            return "unused"
        }
        #expect(result.map(\.decision) == [.matched("B1")])
        #expect(hashCalls.withLock { $0 } == 0)
    }

    @Test func secondCopyOfTheSameBookIsADuplicate() throws {
        let matcher = BookMatcher(books: [book("B1", size: 1_000, hash: "abc")], isDownloaded: { _ in false })
        let result = try matcher.decide([
            file("L1/a.cbz", size: 1_000), file("backup/a copy.cbz", size: 1_000),
        ]) { _ in "abc" }
        #expect(result.map(\.decision) == [.matched("B1"), .duplicate(of: "L1/a.cbz")])
    }

    @Test func alreadyDownloadedBookIsNotImportedAgain() throws {
        let matcher = BookMatcher(books: [book("B1", size: 1_000, hash: "abc")], isDownloaded: { $0 == "B1" })
        let result = try matcher.decide([file("L1/a.cbz", size: 1_000)]) { _ in "abc" }
        #expect(result.map(\.decision) == [.alreadyDownloaded("B1")])
    }

    @Test func hashErrorFailsOnlyThatFile() throws {
        struct ReadError: Error, LocalizedError { var errorDescription: String? { "disk read failed" } }
        let matcher = BookMatcher(
            books: [book("B1", size: 1_000, hash: "abc"), book("B2", size: 2_000, hash: "def")],
            isDownloaded: { _ in false })
        let result = try matcher.decide([file("bad.cbz", size: 1_000), file("good.cbz", size: 2_000)]) { file in
            if file.relativePath == "bad.cbz" { throw ReadError() }
            return "def"
        }
        #expect(result.map(\.decision) == [.failed(message: "disk read failed"), .matched("B2")])
    }

    @Test func cancellationStopsTheWholeRun() {
        let matcher = BookMatcher(books: [book("B1", size: 1_000, hash: "abc")], isDownloaded: { _ in false })
        #expect(throws: CancellationError.self) {
            try matcher.decide([file("a.cbz", size: 1_000)]) { _ in throw CancellationError() }
        }
    }
}

@Suite struct LocalComicScannerTests {
    private func makeFolder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "scan-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appending(path: "Lib/Series"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appending(path: "Lib/Series/a.cbz"))
        try Data("x".utf8).write(to: root.appending(path: "Lib/Series/b.CBR"))
        try Data("x".utf8).write(to: root.appending(path: "Lib/Series/notes.txt"))
        try Data("x".utf8).write(to: root.appending(path: "Lib/.DS_Store"))
        return root
    }

    @Test func findsComicsWithRelativePathsAndSkipsHiddenAndUnknownFiles() throws {
        let root = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try LocalComicScanner(root: root).scan()
        #expect(files.map(\.relativePath) == ["Lib/Series/a.cbz", "Lib/Series/b.CBR"])
        #expect(files.map(\.sizeBytes) == [1, 1])
    }

    @Test func removesFoldersLeftEmptyAndKeepsTheRoot() throws {
        let root = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["a.cbz", "b.CBR", "notes.txt"] {
            try FileManager.default.removeItem(at: root.appending(path: "Lib/Series/\(name)"))
        }
        try LocalComicScanner(root: root).removeEmptyFolders()
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "Lib/Series").path))
        #expect(FileManager.default.fileExists(atPath: root.path))
    }

    @Test func viewableFormatsAreTheOnesWithExtractors() {
        #expect(LocalComicFormat.cbz.isViewable && LocalComicFormat.pdf.isViewable && LocalComicFormat.epub.isViewable)
        #expect(!LocalComicFormat.cbr.isViewable && !LocalComicFormat.rar.isViewable)
        #expect(!LocalComicFormat.sevenZip.isViewable)
    }
}

@Suite struct LocalImportStateStoreTests {
    @Test func reportAndHashCacheRoundTrip() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "state-\(UUID().uuidString)/state.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = JSONLocalImportStateStore(fileURL: file)
        #expect(try store.load() == LocalImportState())

        let state = LocalImportState(
            report: LocalImportReport(
                entries: [LocalImportEntry(
                    relativePath: "L/a.cbr", sizeBytes: 9,
                    outcome: .unmatched(reason: .differentFileOnServer(title: "Book 1")))],
                lastRun: LocalImportRunSummary(
                    date: baseDate, imported: 2, alreadyDownloaded: 1, duplicates: 0, unmatched: 1, failed: 0)),
            hashes: ["L/a.cbr": CachedFileHash(sizeBytes: 9, modifiedSeconds: 5, hash: "abc")])
        try store.save(state)
        #expect(try store.load() == state)
    }

    @Test func onlyComicsThatCanBeOpenedAreFlaggedViewable() {
        #expect(LocalImportEntry(relativePath: "a/b.cbz", sizeBytes: 1, outcome: .failed(message: "x")).canView)
        #expect(!LocalImportEntry(relativePath: "a/b.cbr", sizeBytes: 1, outcome: .failed(message: "x")).canView)
    }
}

/// The service end to end with a stub server listing and a stub registrar. The registrar does not move files,
/// so the folder still holds them afterwards, which is what a re-run sees.
@Suite struct LocalImportServiceTests {
    private struct StubCatalog: ImportBookCatalog {
        let books: [KomgaBook]
        func allBooks() async throws -> [KomgaBook] { books }
    }

    private final class RecordingRegistrar: LocalBookRegistrar {
        let failingBookIds: Set<KomgaBookId>
        let registered = Mutex<[KomgaBookId]>([])
        init(failingBookIds: Set<KomgaBookId> = []) { self.failingBookIds = failingBookIds }

        func register(bookId: KomgaBookId, from file: URL, hashChecked: Bool) async throws -> String {
            if failingBookIds.contains(bookId) { throw OfflineError.integrityCheckFailed("bad file") }
            registered.withLock { $0.append(bookId) }
            return "Title \(bookId)"
        }
    }

    private let series = Fixtures.series("S1", library: "L1", title: "Series", booksCount: 2)

    private func book(_ id: String, size: Int64, hash: String) -> KomgaBook {
        var book = Fixtures.book(id, series: series, number: 1)
        book.sizeBytes = size
        book.fileHash = hash
        return book
    }

    private func makeFolder(_ files: [(String, Int)]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "svc-\(UUID().uuidString)")
        for (path, size) in files {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 0x41, count: size).write(to: url)
        }
        return root
    }

    @Test func matchedFilesAreRegisteredAndTheRestReported() async throws {
        let env = try await OfflineTestEnvironment.make()
        defer { env.cleanup() }
        let root = try makeFolder([("L1/a.cbz", 1_000), ("L1/unknown.cbz", 7), ("copy/a.cbz", 1_000)])
        defer { try? FileManager.default.removeItem(at: root) }
        let registrar = RecordingRegistrar()
        let stateFile = env.root.appending(path: "state.json")
        let service = LocalImportService(
            root: root, catalog: StubCatalog(books: [book("B1", size: 1_000, hash: "abc")]), registrar: registrar,
            store: env.store, stateStore: JSONLocalImportStateStore(fileURL: stateFile),
            hash: { _ in "abc" }, now: { baseDate })

        let report = try await service.run(onProgress: { _ in })

        #expect(registrar.registered.withLock { $0 } == ["B1"])
        #expect(report.entries.map(\.relativePath) == ["L1/unknown.cbz", "copy/a.cbz"])
        #expect(report.entries.map(\.outcome) == [
            .unmatched(reason: .noServerMatch), .duplicate(of: "L1/a.cbz"),
        ])
        #expect(report.lastRun == LocalImportRunSummary(
            date: baseDate, imported: 1, alreadyDownloaded: 0, duplicates: 1, unmatched: 1, failed: 0))
        #expect(try JSONLocalImportStateStore(fileURL: stateFile).load().report == report)
    }

    @Test func oneFailedRegistrationDoesNotStopTheBatch() async throws {
        let env = try await OfflineTestEnvironment.make()
        defer { env.cleanup() }
        let root = try makeFolder([("L1/a.cbz", 1_000), ("L1/b.cbz", 2_000)])
        defer { try? FileManager.default.removeItem(at: root) }
        let registrar = RecordingRegistrar(failingBookIds: ["B1"])
        let service = LocalImportService(
            root: root,
            catalog: StubCatalog(books: [book("B1", size: 1_000, hash: "a"), book("B2", size: 2_000, hash: "b")]),
            registrar: registrar, store: env.store,
            stateStore: JSONLocalImportStateStore(fileURL: env.root.appending(path: "state.json")),
            hash: { $0.lastPathComponent == "a.cbz" ? "a" : "b" }, now: { baseDate })

        let report = try await service.run(onProgress: { _ in })

        #expect(registrar.registered.withLock { $0 } == ["B2"])
        #expect(report.entries.map(\.outcome) == [.failed(message: "Integrity check failed: bad file")])
        #expect(report.lastRun?.imported == 1)
        #expect(report.lastRun?.failed == 1)
    }

    @Test func emptyImportFolderReportsNothing() async throws {
        let env = try await OfflineTestEnvironment.make()
        defer { env.cleanup() }
        let root = env.root.appending(path: "empty-import", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let service = LocalImportService(
            root: root, catalog: StubCatalog(books: []), registrar: RecordingRegistrar(), store: env.store,
            stateStore: JSONLocalImportStateStore(fileURL: env.root.appending(path: "state.json")))
        let report = try await service.run(onProgress: { _ in })
        #expect(report.entries.isEmpty)
        #expect(report.lastRun == nil)
    }
}
