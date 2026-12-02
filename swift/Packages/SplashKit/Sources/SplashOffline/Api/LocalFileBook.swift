import Foundation
import KomgaAPI

/// The stand-in book, series and library for a comic outside the library. Ids carry a `local:` prefix so they
/// cannot collide with a server id, and nothing here is written to the offline store.
public enum LocalFileBook {
    public static let libraryId = KomgaLibraryId(rawValue: "local:library")
    public static let seriesId = KomgaSeriesId(rawValue: "local:series")
    private static let epoch = Date(timeIntervalSince1970: 0)

    /// Keyed by the path inside the Import folder, which is what the user sees in the report.
    public static func bookId(for file: LocalComicFile) -> KomgaBookId {
        KomgaBookId(rawValue: "local:" + file.relativePath)
    }

    /// The reader only needs the profile to route a book. Formats the reader cannot open are never routed here.
    static func profile(for format: LocalComicFormat?) -> MediaProfile {
        switch format {
        case .pdf: .pdf
        case .epub: .epub
        default: .divina
        }
    }

    static func mediaType(for format: LocalComicFormat?) -> String {
        switch format {
        case .pdf: "application/pdf"
        case .epub: "application/epub+zip"
        case .cbz, .zip: "application/zip"
        default: "application/octet-stream"
        }
    }

    /// `pagesCount` stays 0: the page list comes from the archive, not from this record.
    public static func book(for file: LocalComicFile) -> SplashBook {
        let format = LocalComicFormat(fileURL: file.url)
        let title = (file.url.lastPathComponent as NSString).deletingPathExtension
        let modified = file.modified
        return SplashBook(book: KomgaBook(
            id: bookId(for: file), seriesId: seriesId, seriesTitle: "Import folder", libraryId: libraryId,
            name: file.url.lastPathComponent, url: file.relativePath, number: 1,
            created: modified, lastModified: modified, fileLastModified: modified,
            sizeBytes: file.sizeBytes, size: "",
            media: Media(
                status: .ready, mediaType: mediaType(for: format), pagesCount: 0, comment: "",
                epubDivinaCompatible: false, epubIsKepub: false, mediaProfile: profile(for: format)),
            metadata: KomgaBookMetadata(
                title: title, summary: "", number: "1", numberSort: 1, releaseDate: nil, authors: [], tags: [],
                isbn: "", links: [], created: modified, lastModified: modified),
            readProgress: nil, deleted: false, fileHash: "", oneshot: true))
    }

    public static func series() -> KomgaSeries {
        KomgaSeries(
            id: seriesId, libraryId: libraryId, name: "Import folder", url: "", booksCount: 1, booksReadCount: 0,
            booksUnreadCount: 1, booksInProgressCount: 0,
            metadata: KomgaSeriesMetadata(
                status: .ongoing, title: "Import folder", titleSort: "Import folder", publisher: "", language: "",
                genres: [], tags: [], totalBookCount: nil),
            deleted: false, oneshot: true,
            booksMetadata: KomgaSeriesBookMetadata(
                authors: [], tags: [], releaseDate: nil, summary: "", summaryNumber: "", created: epoch,
                lastModified: epoch),
            created: epoch, lastModified: epoch, fileLastModified: epoch)
    }
}
