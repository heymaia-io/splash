import Foundation

/// What the import reports for the files still in the Import folder, plus a summary of the last run. Files that
/// were imported leave the folder, so they are counted in `lastRun` and no longer listed.
public struct LocalImportReport: Codable, Equatable, Sendable {
    public var entries: [LocalImportEntry]
    public var lastRun: LocalImportRunSummary?

    public init(entries: [LocalImportEntry] = [], lastRun: LocalImportRunSummary? = nil) {
        self.entries = entries
        self.lastRun = lastRun
    }
}

public struct LocalImportEntry: Codable, Equatable, Identifiable, Sendable {
    public var relativePath: String
    public var sizeBytes: Int64
    public var outcome: LocalImportOutcome

    public var id: String { relativePath }

    public init(relativePath: String, sizeBytes: Int64, outcome: LocalImportOutcome) {
        self.relativePath = relativePath
        self.sizeBytes = sizeBytes
        self.outcome = outcome
    }

    /// Whether the reader can open this file. Reported files that cannot be opened still appear in the list.
    public var canView: Bool {
        LocalComicFormat(fileURL: URL(filePath: relativePath))?.isViewable == true
    }
}

public enum LocalImportOutcome: Codable, Equatable, Sendable {
    case alreadyDownloaded(title: String)
    case duplicate(of: String)
    case unmatched(reason: LocalImportUnmatchedReason)
    case failed(message: String)
}

public enum LocalImportUnmatchedReason: Codable, Equatable, Sendable {
    case noServerMatch
    case differentFileOnServer(title: String)
}

public struct LocalImportRunSummary: Codable, Equatable, Sendable {
    public var date: Date
    public var imported: Int
    public var alreadyDownloaded: Int
    public var duplicates: Int
    public var unmatched: Int
    public var failed: Int

    public init(
        date: Date, imported: Int, alreadyDownloaded: Int, duplicates: Int, unmatched: Int, failed: Int
    ) {
        self.date = date
        self.imported = imported
        self.alreadyDownloaded = alreadyDownloaded
        self.duplicates = duplicates
        self.unmatched = unmatched
        self.failed = failed
    }
}

/// Text for a failure shown in the report. `localizedDescription` turns errors without `LocalizedError`
/// into "operation couldn't be completed", so prefer the error's own description.
public func importFailureMessage(for error: any Error) -> String {
    if let localized = error as? LocalizedError, let text = localized.errorDescription { return text }
    // `OfflineError` is `CustomStringConvertible`, so this yields its readable description.
    return String(describing: error)
}

/// Hash of a local file, valid only while the file keeps the same size and modified time.
public struct CachedFileHash: Codable, Equatable, Sendable {
    public var sizeBytes: Int64
    public var modifiedSeconds: Int64
    public var hash: String

    public init(sizeBytes: Int64, modifiedSeconds: Int64, hash: String) {
        self.sizeBytes = sizeBytes
        self.modifiedSeconds = modifiedSeconds
        self.hash = hash
    }
}

/// Everything the import persists between runs: the report and the hash cache, so a re-run does not re-read
/// files that have not changed.
public struct LocalImportState: Codable, Equatable, Sendable {
    public var report: LocalImportReport
    /// Keyed by `LocalComicFile.relativePath`.
    public var hashes: [String: CachedFileHash]

    public init(report: LocalImportReport = LocalImportReport(), hashes: [String: CachedFileHash] = [:]) {
        self.report = report
        self.hashes = hashes
    }
}

public protocol LocalImportStateStore: Sendable {
    func load() throws -> LocalImportState
    func save(_ state: LocalImportState) throws
}

/// JSON file in Application Support, written atomically so an interrupted save keeps the previous state.
public struct JSONLocalImportStateStore: LocalImportStateStore {
    private let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() throws -> LocalImportState {
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else {
            return LocalImportState()
        }
        return try JSONDecoder().decode(LocalImportState.self, from: Data(contentsOf: fileURL))
    }

    public func save(_ state: LocalImportState) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: fileURL, options: .atomic)
    }
}
