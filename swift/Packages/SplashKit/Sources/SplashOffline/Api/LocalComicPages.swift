import Foundation
import KomgaAPI

/// Which entries of a comic archive are pages, and in what order. Pure, so the rule is tested without a file.
public enum LocalComicPageOrder {
    private static let mediaTypes: [String: String] = [
        "jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png", "gif": "image/gif",
        "webp": "image/webp", "avif": "image/avif", "bmp": "image/bmp",
    ]

    /// Image entries in reading order. Zip tools add folders, hidden files and `__MACOSX` metadata for archives
    /// made on a Mac; those are skipped. Natural sort puts `page 2` before `page 10`, as Finder does.
    public static func pageNames(from entryNames: [String]) -> [String] {
        entryNames
            .filter(isPage)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public static func mediaType(forPage name: String) -> String {
        mediaTypes[(name as NSString).pathExtension.lowercased()] ?? "image/jpeg"
    }

    private static func isPage(_ name: String) -> Bool {
        let components = name.split(separator: "/")
        guard let last = components.last, !last.hasPrefix("."), !components.contains("__MACOSX") else { return false }
        return mediaTypes[(name as NSString).pathExtension.lowercased()] != nil
    }
}

/// Lists and reads the pages of a comic file outside the library. CBZ/ZIP pages are archive entries; PDF pages
/// are rendered one at a time. Other formats have no reader and throw `KomgaAPIError.unsupported`.
public struct LocalComicPageReader: Sendable {
    private let zip: ZipEntryExtractor
    private let pdf: PdfPageExtractor

    public init(zip: ZipEntryExtractor = ZipEntryExtractor(), pdf: PdfPageExtractor = PdfPageExtractor()) {
        self.zip = zip
        self.pdf = pdf
    }

    /// Pages in reading order, numbered from 1 as the Komga page API numbers them.
    public func pages(of file: LocalComicFile) async throws -> [KomgaBookPage] {
        switch LocalComicFormat(fileURL: file.url) {
        case .cbz, .zip:
            let names = LocalComicPageOrder.pageNames(from: try await zip.entryNames(file: file.url))
            return names.enumerated().map { index, name in
                KomgaBookPage(
                    number: index + 1, fileName: name, mediaType: LocalComicPageOrder.mediaType(forPage: name),
                    width: nil, height: nil, sizeBytes: 0, size: "")
            }
        case .pdf:
            let count = try pdf.pageCount(file: file.url)
            return (0..<count).map { index in
                KomgaBookPage(
                    number: index + 1, fileName: "page-\(index + 1).pdf", mediaType: "application/pdf",
                    width: nil, height: nil, sizeBytes: 0, size: "")
            }
        default:
            throw KomgaAPIError.unsupported("This format cannot be read in Splash")
        }
    }

    /// Bytes of one page: the image entry for CBZ/ZIP, a one-page PDF for PDF (as the server serves it).
    public func pageData(of file: LocalComicFile, number: Int) async throws -> Data {
        let pages = try await pages(of: file)
        guard let page = pages.first(where: { $0.number == number }) else {
            throw OfflineError.invalidArgument("Page \(number) does not exist")
        }
        switch LocalComicFormat(fileURL: file.url) {
        case .pdf: return try pdf.singlePagePDF(file: file.url, page: number)
        default: return try await zip.entryBytes(file: file.url, entryName: page.fileName)
        }
    }
}
