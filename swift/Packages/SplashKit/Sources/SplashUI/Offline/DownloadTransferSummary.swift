import Foundation
import SplashOffline

/// Aggregate of the transfers still in flight, behind the one global progress bar on the Downloads tab.
/// Kept out of the view so the counting rules can be tested without rendering anything.
public struct DownloadTransferSummary: Equatable, Sendable {
    /// Queued or downloading. Queued books have no byte total yet, so they count here but not in the bytes.
    public let activeCount: Int
    public let failedCount: Int
    public let completedBytes: Int64
    public let totalBytes: Int64

    public init(downloads: [BookDownload]) {
        let active = downloads.filter { $0.status == .queued || $0.status == .downloading }
        activeCount = active.count
        failedCount = downloads.filter { $0.status == .failed }.count
        completedBytes = active.reduce(0) { $0 + $1.completedBytes }
        totalBytes = active.reduce(0) { $0 + $1.totalBytes }
    }

    public var isActive: Bool { activeCount > 0 }

    /// Bytes done over bytes known so far, clamped to 0...1 (a book can report more bytes than its total).
    public var fraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, Double(completedBytes) / Double(totalBytes))
    }
}
