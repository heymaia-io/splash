import Testing
@testable import SplashUI
@testable import SplashOffline
@testable import KomgaAPI

@Suite struct DownloadTransferSummaryTests {
    @Test func aggregatesOnlyInFlightBytes() {
        let summary = DownloadTransferSummary(downloads: [
            BookDownload(bookId: "B1", status: .downloading, totalBytes: 100, completedBytes: 25),
            BookDownload(bookId: "B2", status: .downloading, totalBytes: 300, completedBytes: 225),
            BookDownload(bookId: "B3", status: .complete, totalBytes: 999, completedBytes: 999),
            BookDownload(bookId: "B4", status: .failed, totalBytes: 50, completedBytes: 10),
        ])
        #expect(summary.activeCount == 2)
        #expect(summary.failedCount == 1)
        #expect(summary.completedBytes == 250)
        #expect(summary.totalBytes == 400)
        #expect(summary.fraction == 0.625)
        #expect(summary.isActive)
    }

    @Test func queuedBooksCountButAddNoBytes() {
        let summary = DownloadTransferSummary(downloads: [BookDownload(bookId: "B1", status: .queued)])
        #expect(summary.activeCount == 1)
        #expect(summary.fraction == 0)
    }

    @Test func emptyOrFinishedIsNotActive() {
        #expect(!DownloadTransferSummary(downloads: []).isActive)
        let done = DownloadTransferSummary(downloads: [
            BookDownload(bookId: "B1", status: .complete, totalBytes: 10, completedBytes: 10),
        ])
        #expect(!done.isActive)
        #expect(done.fraction == 0)
    }

    @Test func fractionIsClampedWhenBytesOverrunTheTotal() {
        let summary = DownloadTransferSummary(downloads: [
            BookDownload(bookId: "B1", status: .downloading, totalBytes: 100, completedBytes: 150),
        ])
        #expect(summary.fraction == 1)
    }
}
