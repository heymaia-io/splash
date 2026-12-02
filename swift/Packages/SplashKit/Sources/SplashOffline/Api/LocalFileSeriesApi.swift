import Foundation
import KomgaAPI

/// Series API that adds the stand-in series for files outside the library. The reader asks for it because a
/// book always has a series; every other series call goes to `fallback`.
public struct LocalFileSeriesApi: KomgaSeriesApi {
    private let fallback: any KomgaSeriesApi

    public init(fallback: any KomgaSeriesApi) {
        self.fallback = fallback
    }

    public func getOneSeries(_ seriesId: KomgaSeriesId) async throws -> KomgaSeries {
        guard seriesId == LocalFileBook.seriesId else { return try await fallback.getOneSeries(seriesId) }
        return LocalFileBook.series()
    }

    public func getSeriesList(search: KomgaSeriesSearch, pageRequest: KomgaPageRequest?) async throws -> Page<KomgaSeries> {
        try await fallback.getSeriesList(search: search, pageRequest: pageRequest)
    }

    public func getNewSeries(
        libraryIds: [KomgaLibraryId]?, oneshot: Bool?, deleted: Bool?, pageRequest: KomgaPageRequest?
    ) async throws -> Page<KomgaSeries> {
        try await fallback.getNewSeries(libraryIds: libraryIds, oneshot: oneshot, deleted: deleted, pageRequest: pageRequest)
    }

    public func getUpdatedSeries(
        libraryIds: [KomgaLibraryId]?, oneshot: Bool?, deleted: Bool?, pageRequest: KomgaPageRequest?
    ) async throws -> Page<KomgaSeries> {
        try await fallback.getUpdatedSeries(libraryIds: libraryIds, oneshot: oneshot, deleted: deleted, pageRequest: pageRequest)
    }

    public func analyze(_ seriesId: KomgaSeriesId) async throws { try await fallback.analyze(seriesId) }
    public func refreshMetadata(_ seriesId: KomgaSeriesId) async throws { try await fallback.refreshMetadata(seriesId) }
    public func markAsRead(_ seriesId: KomgaSeriesId) async throws { try await fallback.markAsRead(seriesId) }
    public func markAsUnread(_ seriesId: KomgaSeriesId) async throws { try await fallback.markAsUnread(seriesId) }
    public func delete(_ seriesId: KomgaSeriesId) async throws { try await fallback.delete(seriesId) }

    public func update(_ seriesId: KomgaSeriesId, request: KomgaSeriesMetadataUpdateRequest) async throws {
        try await fallback.update(seriesId, request: request)
    }

    public func getDefaultThumbnail(_ seriesId: KomgaSeriesId) async throws -> Data? {
        try await fallback.getDefaultThumbnail(seriesId)
    }

    public func getThumbnail(_ seriesId: KomgaSeriesId, thumbnailId: KomgaThumbnailId) async throws -> Data {
        try await fallback.getThumbnail(seriesId, thumbnailId: thumbnailId)
    }

    public func getThumbnails(_ seriesId: KomgaSeriesId) async throws -> [KomgaSeriesThumbnail] {
        try await fallback.getThumbnails(seriesId)
    }

    public func uploadThumbnail(_ seriesId: KomgaSeriesId, file: Data, filename: String, selected: Bool) async throws
        -> KomgaSeriesThumbnail {
        try await fallback.uploadThumbnail(seriesId, file: file, filename: filename, selected: selected)
    }

    public func selectThumbnail(_ seriesId: KomgaSeriesId, thumbnailId: KomgaThumbnailId) async throws {
        try await fallback.selectThumbnail(seriesId, thumbnailId: thumbnailId)
    }

    public func deleteThumbnail(_ seriesId: KomgaSeriesId, thumbnailId: KomgaThumbnailId) async throws {
        try await fallback.deleteThumbnail(seriesId, thumbnailId: thumbnailId)
    }

    public func getAllCollectionsBySeries(_ seriesId: KomgaSeriesId) async throws -> [KomgaCollection] {
        try await fallback.getAllCollectionsBySeries(seriesId)
    }
}
