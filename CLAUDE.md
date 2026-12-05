# CLAUDE.md

## What this is

**Splash** is a native iOS client for [Komga](https://github.com/gotson/komga), the self-hosted comic, manga and
ebook server. It is a Swift/SwiftUI port of [Komelia](https://github.com/Snd-R/Komelia), the Kotlin Multiplatform
Komga client, rebuilt around Apple frameworks and extended with full offline reading.

Splash is an unofficial, independent client and is not affiliated with or endorsed by the Komga project.

**All work happens in `swift/`.** The `kotlin/` folder is an upstream Komelia clone kept as a read-only reference
(it has its own `.git` and is gitignored by this repo). Do not edit anything under `kotlin/`, and do not port
Android- or desktop-specific behaviour from it unless it is explicitly requested.

## Features

- **Library browsing**: home, libraries, series, one-shots, collections, read lists and search.
- **Readers**: paged (spreads, right-to-left, scale types, page transitions) and continuous/webtoon for images,
  Readium for EPUB, and PDFKit-backed vector rendering for PDF.
- **Offline mode**: books are downloaded through a background `URLSession`, verified with XXH3, stored locally and
  served by an offline implementation of the same Komga API protocols, so every screen works unchanged without a
  server. Read progress and metadata edits are queued and synced back when online.
- **Downloads**: library, series and book downloads, multi-select of series, a global transfer bar while transfers
  run, a Transfers screen, a Downloads tab that is the library pinned to the offline store (search, sort and filters
  all work), and a download icon on series cards that have downloaded books.
- **Local import**: comics copied into the app's Import folder over USB (Files app or Finder) are matched to server
  books by XXH3 hash. Matches are moved into the download area and become ordinary downloads. Unmatched files stay in
  Import and are listed under Settings › Import › Files left in Import, where they open in the reader without being
  treated as downloads and without saving progress. Runs online only, behind the premium gate.
- **Live updates**: the server's SSE stream drives incremental refreshes of open screens and thumbnail invalidation.
- **Adaptive UI**: single column on iPhone, split view on iPad, with keyboard shortcuts.
- **No telemetry**: the app collects no user data. The privacy policy inherited from upstream Komelia is in its
  repository (`PRIVACY_POLICY.MD`), not in this one.

## Repository layout

| Path                                      | Contents                                                                                          |
| ----------------------------------------- | ------------------------------------------------------------------------------------------------- |
| `swift/Splash.xcodeproj`, `swift/Splash/` | iOS app target (iOS 18+) and its resources; entry point `swift/Splash/App/SplashApp.swift`        |
| `swift/Packages/SplashKit`                | Main local SPM package, one target per upstream Gradle module                                     |
| `swift/Packages/SplashEpubKit`            | Readium-based EPUB reader; separate package because Readium is iOS-only                           |
| `swift/Config`                            | `Info.plist`, StoreKit configuration                                                              |
| `docs/port-map.md`                        | 1:1 mapping from Komelia's Kotlin symbols to their Swift counterparts, plus deliberate deviations |
| `docs/wire-format.md`                     | The Komga wire contract (107 operations) the client is built against                              |
| `fixtures/komga`                          | Dockerized Komga instance with deterministic seed data, used by the contract tests                |
| `tools/wire_contract_check.py`            | Checks the client's requests against `fixtures/komga/openapi.json`                                |
| `graphify-out/`                           | Knowledge graph of the repository (see below)                                                     |
| `TRADEMARKS.md`                           | What the code license does and does not grant over the name and icon                              |

### `SplashKit` targets, in dependency order

```
KomgaAPI        models, identifiers, search conditions, API protocols (no networking)
KomgaRemote     HTTP clients, cookie/API-key auth, SSE session
SplashCore      settings, auth/secrets, image and color types
SplashOffline   offline domain model, download and sync engines, action queue
SplashDB        GRDB persistence implementing the Core/Offline repository protocols
SplashImage     ImageIO/Core Graphics decoding pipeline
SplashUI        SwiftUI screens and view models (depends only on protocols)
SplashAppShared composition root (AppModule)
```

`SplashOffline` also holds the local import (`Sources/SplashOffline/Import`) and the offline-backed API for files
outside the library (`Sources/SplashOffline/Api/LocalFileKomgaApi.swift`).

`Package.swift` enforces the dependency direction: UI and domain code never see a concrete API or database type,
only the protocols in `KomgaAPI`, `SplashCore` and `SplashOffline`. Keep it that way when adding code.

## Local import

How the Import feature fits together, for whoever changes it:

1. `AppModule.makeDefault` creates `Documents/Import` at launch. `swift/Config/Splash-Info.plist` sets
   `UIFileSharingEnabled` and `LSSupportsOpeningDocumentsInPlace`, which make the folder visible in Files and Finder.
2. `LocalImportService` (`SplashOffline/Import`) scans the folder (`LocalComicScanner`), lists every non-deleted server
   book once (`RemoteBookCatalog`), and decides each file with `BookMatcher`. Files are pre-filtered by size and then
   hashed with XXH3. Name and size are used only for books whose server hash is empty. Hashes and the last report are
   cached in `import-state.json` in Application Support, keyed by relative path, size and modified time.
3. A match goes through `BookFileRegistrar` to `BookDownloadService.importLocal`. That moves the file into the download
   root and runs the same registration as a download (`registerImport`). If registration fails the file is moved back
   to Import, never deleted.
4. The book is recorded with `URLSessionDownloadManager.recordImported`, which writes the `complete` `BookDownload`
   row and emits `.bookDownloadCompleted`. Anything that records a finished download must use this path. Writing the
   row to the store directly leaves the download icons and the Library and Downloads tabs stale until restart.
5. Unmatched files stay in Import. `LocalFileKomgaApi` (a decorator over `OfflineKomgaApi`) serves one such file to the
   reader as a synthetic book with id `local:<relative path>` and a stand-in series. `ReadRequest.localFile` routes it
   to that API and turns off progress saving. CBZ, ZIP and PDF can be read. CBR, RAR, 7z and EPUB files are listed but
   cannot be opened in the image reader.
6. UI: `LocalImportController` (`SplashUI/Offline`) drives `LocalImportView` and `LocalImportReportView`, opened from
   Settings › Import. The row appears only when the app supplies a controller. The screen is gated by the premium
   access policy, disabled in offline mode, and keeps the screen awake during a run. Report entries reach the reader
   through the `openReader` environment value.

Design notes: moving rather than copying avoids double storage, because Import and the download root share one
container volume. The import runs in the foreground only and needs the server, since it uses the server's book list and
the matched books' metadata.

## Requirements

- Xcode 16 or later (Swift 6 toolchain)
- iOS 18+ device or simulator
- macOS 15+ to run the package tests on the host
- Docker, for the fixture server used by the contract tests

## Building

Open `swift/Splash.xcodeproj` in Xcode and run the `Splash` scheme, or build from the command line:

```sh
xcodebuild -project swift/Splash.xcodeproj -scheme Splash \
  -destination 'platform=iOS Simulator,name=iPhone 16' build
```

**Signing:** the Apple Developer team ID must never be committed to `project.pbxproj`. Pass it at build time
(for example `DEVELOPMENT_TEAM=<id>` on the `xcodebuild` command line) and keep it out of the repo.

## Testing

`SplashKit` builds for macOS, so its tests run on the host without a simulator:

```sh
cd swift/Packages/SplashKit
swift test
```

The contract tests in `KomgaRemoteTests` need the fixture server:

```sh
cd fixtures/komga
./setup.sh          # generate CBZs, start the container, seed data, dump openapi.json
docker compose down # stop; data persists in ./data (gitignored)
```

The fixture server listens on `http://localhost:25601` with the credentials documented in `fixtures/komga/README.md`.

## Attribution and licensing

Splash is licensed under the Apache License 2.0 (see `LICENSE`). The **name "Splash" and the app icon are not covered
by that license**. Forks must use a different name and icon (see `TRADEMARKS.md`).

It is a derivative work of [Komelia](https://github.com/Snd-R/Komelia) (Apache 2.0) and of
[komga-client](https://github.com/Snd-R/komga-client) (MIT), both by Snd-R. `NOTICE` records the attributions and the
bundled third-party licenses, which are also shown in the app under Settings › Third-party licenses. Keep `NOTICE`
up to date when adding dependencies.

## Working with the graph

`graphify-out/` is the knowledge graph of this repository. Its contents may predate the Swift port, so check
`GRAPH_REPORT.md` before relying on it, and regenerate it after significant changes:

- `/graphify --update`: re-run to refresh the graph (and this file's architecture notes if they go stale)
- `graphify query "<question>"`: ask the graph directly instead of grepping
- `graphify path "A" "B"`: shortest path between two concepts or entities
- `graphify explain "SomeSymbol"`: plain-language explanation of a node
