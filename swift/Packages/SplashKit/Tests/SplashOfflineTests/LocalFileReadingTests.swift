import CoreGraphics
import Foundation
import KomgaAPI
import Testing

@testable import SplashOffline

@Suite struct LocalComicPageOrderTests {
    @Test func keepsOnlyImagesInNaturalOrder() {
        let names = [
            "vol/page10.png", "vol/page2.png", "vol/notes.txt", "vol/.hidden.png", "__MACOSX/vol/._page3.png",
            "vol/", "vol/cover.JPG",
        ]
        #expect(LocalComicPageOrder.pageNames(from: names) == ["vol/cover.JPG", "vol/page2.png", "vol/page10.png"])
    }

    @Test func mediaTypeFollowsExtensionCaseInsensitively() {
        #expect(LocalComicPageOrder.mediaType(forPage: "a.JPG") == "image/jpeg")
        #expect(LocalComicPageOrder.mediaType(forPage: "a.webp") == "image/webp")
    }
}

@Suite struct LocalBookDescriptionTests {
    private func file(_ path: String) -> LocalComicFile {
        LocalComicFile(relativePath: path, url: URL(filePath: "/import/\(path)"), sizeBytes: 5, modified: baseDate)
    }

    @Test func profileFollowsFormat() {
        #expect(LocalFileBook.book(for: file("a.cbz")).media.mediaProfile == .divina)
        #expect(LocalFileBook.book(for: file("a.pdf")).media.mediaProfile == .pdf)
        #expect(LocalFileBook.book(for: file("a.epub")).media.mediaProfile == .epub)
    }

    @Test func idIsPrefixedSoItCannotCollideWithAServerId() {
        #expect(LocalFileBook.bookId(for: file("Lib/a.cbz")).rawValue == "local:Lib/a.cbz")
    }
}

@Suite struct LocalFileKomgaApiTests {
    private func writeCBZ(in root: URL) async throws -> LocalComicFile {
        let url = root.appending(path: "Lib/Vol 1.cbz")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Written in this order so the archive order differs from the reading order.
        let data = try await GeneratedMedia.cbz(entries: [
            "page10.png", "page2.png", "notes.txt", "__MACOSX/._page2.png",
        ])
        try data.write(to: url)
        return LocalComicFile(relativePath: "Lib/Vol 1.cbz", url: url, sizeBytes: Int64(data.count), modified: baseDate)
    }

    @Test func servesTheFileAsItsOwnBookInReadingOrder() async throws {
        let env = try await OfflineTestEnvironment.make()
        defer { env.cleanup() }
        let file = try await writeCBZ(in: env.root)
        let api = LocalFileKomgaApi(file: file, base: env.api)
        let bookId = LocalFileBook.bookId(for: file)

        let book = try await api.bookApi.getOne(bookId)
        #expect(book.media.mediaProfile == .divina)
        #expect(!book.downloaded)

        let pages = try await api.bookApi.getBookPages(bookId)
        #expect(pages.map(\.fileName) == ["page2.png", "page10.png"])
        #expect(pages.map(\.number) == [1, 2])

        // Each stored entry ends with its archive index byte: page2.png was index 1.
        let firstPage = try await api.bookApi.getPage(bookId, page: 1)
        #expect(firstPage.last == 1)
    }

    @Test func hasNoNeighboursAndKeepsNoProgress() async throws {
        let env = try await OfflineTestEnvironment.make()
        defer { env.cleanup() }
        let file = try await writeCBZ(in: env.root)
        let api = LocalFileKomgaApi(file: file, base: env.api)
        let bookId = LocalFileBook.bookId(for: file)

        #expect(try await api.bookApi.getBookSiblingNext(bookId) == nil)
        #expect(try await api.bookApi.getBookSiblingPrevious(bookId) == nil)
        await #expect(throws: KomgaAPIError.self) {
            try await api.bookApi.markReadProgress(bookId, request: KomgaBookReadProgressUpdateRequest(page: 1))
        }
    }

    @Test func providesTheStandInSeriesForTheReader() async throws {
        let env = try await OfflineTestEnvironment.make()
        defer { env.cleanup() }
        let file = try await writeCBZ(in: env.root)
        let api = LocalFileKomgaApi(file: file, base: env.api)
        let series = try await api.seriesApi.getOneSeries(LocalFileBook.seriesId)
        #expect(series.name == "Import folder")
    }

    @Test func readsPDFPagesAsOnePagePDFs() async throws {
        let env = try await OfflineTestEnvironment.make()
        defer { env.cleanup() }
        let url = env.root.appending(path: "doc.pdf")
        try GeneratedMedia.pdf(pageSizes: [CGSize(width: 100, height: 100), CGSize(width: 200, height: 100)])
            .write(to: url)
        let file = LocalComicFile(relativePath: "doc.pdf", url: url, sizeBytes: 1, modified: baseDate)
        let api = LocalFileKomgaApi(file: file, base: env.api)
        let bookId = LocalFileBook.bookId(for: file)

        #expect(try await api.bookApi.getBookPages(bookId).count == 2)
        let page = try await api.bookApi.getPage(bookId, page: 2)
        #expect(String(decoding: page.prefix(4), as: UTF8.self) == "%PDF")
    }
}
