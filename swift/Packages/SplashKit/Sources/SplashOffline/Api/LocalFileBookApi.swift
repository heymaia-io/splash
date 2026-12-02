import Foundation
import KomgaAPI

/// Book API for one comic outside the library. The file's own book and pages are answered here; every other
/// call goes to `fallback` (the offline API), so nothing about other books changes.
public struct LocalFileBookApi: KomgaBookApi {
    private let file: LocalComicFile
    private let fallback: any KomgaBookApi
    private let pages: LocalComicPageReader

    public init(file: LocalComicFile, fallback: any KomgaBookApi, pages: LocalComicPageReader = LocalComicPageReader()) {
        self.file = file
        self.fallback = fallback
        self.pages = pages
    }

    private func isLocal(_ bookId: KomgaBookId) -> Bool { bookId == LocalFileBook.bookId(for: file) }

    public func getOne(_ bookId: KomgaBookId) async throws -> SplashBook {
        guard isLocal(bookId) else { return try await fallback.getOne(bookId) }
        return LocalFileBook.book(for: file)
    }

    public func getBookPages(_ bookId: KomgaBookId) async throws -> [KomgaBookPage] {
        guard isLocal(bookId) else { return try await fallback.getBookPages(bookId) }
        return try await pages.pages(of: file)
    }

    public func getPage(_ bookId: KomgaBookId, page: Int) async throws -> Data {
        guard isLocal(bookId) else { return try await fallback.getPage(bookId, page: page) }
        return try await pages.pageData(of: file, number: page)
    }

    /// A file outside the library has no neighbours, so the reader never moves on to another book.
    public func getBookSiblingPrevious(_ bookId: KomgaBookId) async throws -> SplashBook? {
        guard isLocal(bookId) else { return try await fallback.getBookSiblingPrevious(bookId) }
        return nil
    }

    public func getBookSiblingNext(_ bookId: KomgaBookId) async throws -> SplashBook? {
        guard isLocal(bookId) else { return try await fallback.getBookSiblingNext(bookId) }
        return nil
    }

    /// Progress is never kept for these files; the reader is opened with progress saving switched off.
    public func markReadProgress(_ bookId: KomgaBookId, request: KomgaBookReadProgressUpdateRequest) async throws {
        guard isLocal(bookId) else { return try await fallback.markReadProgress(bookId, request: request) }
        throw KomgaAPIError.unsupported("Reading progress is not kept for files outside the library")
    }

    public func deleteReadProgress(_ bookId: KomgaBookId) async throws {
        guard isLocal(bookId) else { return try await fallback.deleteReadProgress(bookId) }
        throw KomgaAPIError.unsupported("Reading progress is not kept for files outside the library")
    }

    public func getBookList(search: KomgaBookSearch, pageRequest: KomgaPageRequest?) async throws -> Page<SplashBook> {
        try await fallback.getBookList(search: search, pageRequest: pageRequest)
    }

    public func getLatestBooks(pageRequest: KomgaPageRequest?) async throws -> Page<SplashBook> {
        try await fallback.getLatestBooks(pageRequest: pageRequest)
    }

    public func getBooksOnDeck(libraryIds: [KomgaLibraryId]?, pageRequest: KomgaPageRequest?) async throws -> Page<SplashBook> {
        try await fallback.getBooksOnDeck(libraryIds: libraryIds, pageRequest: pageRequest)
    }

    public func getDuplicateBooks(pageRequest: KomgaPageRequest?) async throws -> Page<SplashBook> {
        try await fallback.getDuplicateBooks(pageRequest: pageRequest)
    }

    public func updateMetadata(_ bookId: KomgaBookId, request: KomgaBookMetadataUpdateRequest) async throws {
        try await fallback.updateMetadata(bookId, request: request)
    }

    public func analyze(_ bookId: KomgaBookId) async throws { try await fallback.analyze(bookId) }
    public func refreshMetadata(_ bookId: KomgaBookId) async throws { try await fallback.refreshMetadata(bookId) }
    public func deleteBook(_ bookId: KomgaBookId) async throws { try await fallback.deleteBook(bookId) }

    public func regenerateThumbnails(forBiggerResultOnly: Bool) async throws {
        try await fallback.regenerateThumbnails(forBiggerResultOnly: forBiggerResultOnly)
    }

    public func getDefaultThumbnail(_ bookId: KomgaBookId) async throws -> Data? {
        try await fallback.getDefaultThumbnail(bookId)
    }

    public func getThumbnail(_ bookId: KomgaBookId, thumbnailId: KomgaThumbnailId) async throws -> Data {
        try await fallback.getThumbnail(bookId, thumbnailId: thumbnailId)
    }

    public func getThumbnails(_ bookId: KomgaBookId) async throws -> [KomgaBookThumbnail] {
        try await fallback.getThumbnails(bookId)
    }

    public func uploadThumbnail(_ bookId: KomgaBookId, file: Data, filename: String, selected: Bool) async throws
        -> KomgaBookThumbnail {
        try await fallback.uploadThumbnail(bookId, file: file, filename: filename, selected: selected)
    }

    public func selectBookThumbnail(_ bookId: KomgaBookId, thumbnailId: KomgaThumbnailId) async throws {
        try await fallback.selectBookThumbnail(bookId, thumbnailId: thumbnailId)
    }

    public func deleteBookThumbnail(_ bookId: KomgaBookId, thumbnailId: KomgaThumbnailId) async throws {
        try await fallback.deleteBookThumbnail(bookId, thumbnailId: thumbnailId)
    }

    public func getAllReadListsByBook(_ bookId: KomgaBookId) async throws -> [KomgaReadList] {
        try await fallback.getAllReadListsByBook(bookId)
    }

    public func getPageThumbnail(_ bookId: KomgaBookId, page: Int) async throws -> Data {
        try await fallback.getPageThumbnail(bookId, page: page)
    }

    public func getReadiumProgression(_ bookId: KomgaBookId) async throws -> R2Progression? {
        try await fallback.getReadiumProgression(bookId)
    }

    public func updateReadiumProgression(_ bookId: KomgaBookId, progression: R2Progression) async throws {
        try await fallback.updateReadiumProgression(bookId, progression: progression)
    }

    public func getReadiumPositions(_ bookId: KomgaBookId) async throws -> R2Positions {
        try await fallback.getReadiumPositions(bookId)
    }

    public func getWebPubManifest(_ bookId: KomgaBookId) async throws -> WPPublication {
        try await fallback.getWebPubManifest(bookId)
    }

    public func getBookEpubResource(_ bookId: KomgaBookId, resourceName: String) async throws -> Data {
        try await fallback.getBookEpubResource(bookId, resourceName: resourceName)
    }
}
