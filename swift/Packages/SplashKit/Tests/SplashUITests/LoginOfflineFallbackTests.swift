import Foundation
import Testing
@testable import SplashUI
@testable import KomgaAPI

/// Auto-login against a server that refuses connections (nothing listens on port 1), so no fixture is needed.
/// The refused connection is classified as unreachable, which is what triggers the offline fallback.
@MainActor
@Suite(.serialized)
struct LoginOfflineFallbackTests {
    private let unreachableURL = URL(string: "http://127.0.0.1:1")!

    @Test func unreachableServerOpensDownloadsWhenAvailable() async throws {
        let session = TestSession(serverURL: unreachableURL, storedSession: true)
        session.offlineAvailable = true
        let model = LoginViewModel(session: session)

        await model.initialize()

        #expect(session.offlineRequests == [unreachableURL.absoluteString])
        #expect(model.state == .success)
        #expect(model.autoLoginError == nil)
    }

    @Test func unreachableServerWithoutDownloadsShowsLoginError() async throws {
        let session = TestSession(serverURL: unreachableURL, storedSession: true)
        session.offlineAvailable = false
        let model = LoginViewModel(session: session)

        await model.initialize()

        // The fallback was asked, declined (premium locked or nothing downloaded), so the normal error stays.
        #expect(session.offlineRequests == [unreachableURL.absoluteString])
        if case .error = model.state {} else { Issue.record("expected error state, got \(model.state)") }
    }
}
