import Foundation
import KomgaAPI

/// What the import decided for one local file. Pure: the caller supplies the hash, so this type does no I/O.
public enum LocalComicDecision: Equatable, Sendable {
    case matched(KomgaBookId)
    /// The server book is already downloaded, so the copy is left in the Import folder.
    case alreadyDownloaded(KomgaBookId)
    /// Another file in this run already claimed the same server book.
    case duplicate(of: String)
    case unmatched(UnmatchedReason)
    /// Hashing failed or the file could not be read.
    case failed(message: String)
}

public enum UnmatchedReason: Equatable, Sendable {
    /// No server book has this size.
    case noServerMatch
    /// A server book has this size, but neither the hash nor (for books without a hash) the name matches.
    case differentFileOnServer(KomgaBookId)
}

/// Matches local files to server books. Komga has no search by hash, path or size, so the caller lists the
/// books once and this type indexes them by size. Only files whose size fits a book are hashed.
public struct BookMatcher: Sendable {
    private let booksBySize: [Int64: [KomgaBook]]
    private let isDownloaded: @Sendable (KomgaBookId) -> Bool

    public init(books: [KomgaBook], isDownloaded: @escaping @Sendable (KomgaBookId) -> Bool) {
        booksBySize = Dictionary(grouping: books, by: \.sizeBytes)
        self.isDownloaded = isDownloaded
    }

    /// Decides each file in order. A server book is claimed by the first file that matches it, so later copies
    /// are reported as duplicates. `hash` runs only for a file that has a size-matching book with a hash; a
    /// cancellation thrown from it stops the whole run, any other error becomes `.failed` for that file.
    public func decide(
        _ files: [LocalComicFile], hash: (LocalComicFile) throws -> String
    ) throws -> [(file: LocalComicFile, decision: LocalComicDecision)] {
        var claimed: [KomgaBookId: String] = [:]
        return try files.map { file in
            (file, try decision(for: file, claimed: &claimed, hash: hash))
        }
    }

    private func decision(
        for file: LocalComicFile, claimed: inout [KomgaBookId: String], hash: (LocalComicFile) throws -> String
    ) throws -> LocalComicDecision {
        let candidates = booksBySize[file.sizeBytes] ?? []
        guard !candidates.isEmpty else { return .unmatched(.noServerMatch) }
        let digest: String
        do {
            digest = candidates.contains { !$0.fileHash.isEmpty } ? try hash(file) : ""
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .failed(message: importFailureMessage(for: error))
        }
        let name = (file.url.lastPathComponent)
        guard let book = candidates.first(where: { matches($0, digest: digest, fileName: name) }) else {
            return .unmatched(.differentFileOnServer(candidates[0].id))
        }
        if let first = claimed[book.id] { return .duplicate(of: first) }
        claimed[book.id] = file.relativePath
        return isDownloaded(book.id) ? .alreadyDownloaded(book.id) : .matched(book.id)
    }

    /// Hash is authoritative. A book without a hash can only be matched by file name.
    private func matches(_ book: KomgaBook, digest: String, fileName: String) -> Bool {
        if book.fileHash.isEmpty { return Self.name(of: book.url) == fileName }
        return digest.caseInsensitiveCompare(book.fileHash) == .orderedSame
    }

    static func name(of serverPath: String) -> String {
        let decoded = serverPath.removingPercentEncoding ?? serverPath
        return (decoded as NSString).lastPathComponent
    }
}
