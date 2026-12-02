import SwiftUI

/// The Import controller for the Settings screens. Nil when the app has no import (tests and previews).
private struct LocalImportControllerKey: EnvironmentKey {
    static let defaultValue: LocalImportController? = nil
}

/// Opens a book in the root reader. Screens pushed from Settings are not children of `AppRootView`, so the
/// root hands them this closure instead of threading `onRead` through every view.
private struct OpenReaderKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable (ReadRequest) -> Void = { _ in }
}

extension EnvironmentValues {
    var localImportController: LocalImportController? {
        get { self[LocalImportControllerKey.self] }
        set { self[LocalImportControllerKey.self] = newValue }
    }

    var openReader: @MainActor @Sendable (ReadRequest) -> Void {
        get { self[OpenReaderKey.self] }
        set { self[OpenReaderKey.self] = newValue }
    }
}
