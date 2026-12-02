import Foundation
import KomgaAPI

/// A `KomgaApi` that serves one comic from the Import folder to the reader (decorator pattern). Book and series
/// calls for that file are answered locally; every other sub-API is the base API's, unchanged. Files opened from
/// the import report use this instead of the server or the offline store.
public struct LocalFileKomgaApi: KomgaApi {
    public let actuatorApi: any KomgaActuatorApi
    public let announcementsApi: any KomgaAnnouncementsApi
    public let bookApi: any KomgaBookApi
    public let collectionsApi: any KomgaCollectionsApi
    public let fileSystemApi: any KomgaFileSystemApi
    public let libraryApi: any KomgaLibraryApi
    public let readListApi: any KomgaReadListApi
    public let referentialApi: any KomgaReferentialApi
    public let seriesApi: any KomgaSeriesApi
    public let settingsApi: any KomgaSettingsApi
    public let tasksApi: any KomgaTaskApi
    public let userApi: any KomgaUserApi

    private let base: any KomgaApi

    public init(file: LocalComicFile, base: any KomgaApi, pages: LocalComicPageReader = LocalComicPageReader()) {
        self.base = base
        actuatorApi = base.actuatorApi
        announcementsApi = base.announcementsApi
        bookApi = LocalFileBookApi(file: file, fallback: base.bookApi, pages: pages)
        collectionsApi = base.collectionsApi
        fileSystemApi = base.fileSystemApi
        libraryApi = base.libraryApi
        readListApi = base.readListApi
        referentialApi = base.referentialApi
        seriesApi = LocalFileSeriesApi(fallback: base.seriesApi)
        settingsApi = base.settingsApi
        tasksApi = base.tasksApi
        userApi = base.userApi
    }

    public func createSSESession() async throws -> any KomgaSSESession {
        try await base.createSSESession()
    }
}
