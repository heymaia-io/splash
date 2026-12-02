import SplashCore
import KomgaAPI
import Observation
import SwiftUI

/// `BookFilterState.BooksSort`
public enum BooksSortOption: String, SortOption {
    case numberAsc, numberDesc
    /// [NUEVO] Title and page-count orderings, so a series can be browsed by name or by length.
    case titleAsc, titleDesc, pagesAsc, pagesDesc
    public var id: String { rawValue }

    var komgaSort: KomgaSort {
        switch self {
        case .numberAsc: KomgaBooksSort.byNumber(.asc)
        case .numberDesc: KomgaBooksSort.byNumber(.desc)
        case .titleAsc: KomgaBooksSort.byTitle(.asc)
        case .titleDesc: KomgaBooksSort.byTitle(.desc)
        case .pagesAsc: KomgaBooksSort.byPagesCount(.asc)
        case .pagesDesc: KomgaBooksSort.byPagesCount(.desc)
        }
    }

    var label: LocalizedStringKey {
        switch self {
        case .numberAsc: "Number (ascending)"
        case .numberDesc: "Number (descending)"
        case .titleAsc: "Title (A–Z)"
        case .titleDesc: "Title (Z–A)"
        case .pagesAsc: "Pages (fewest first)"
        case .pagesDesc: "Pages (most first)"
        }
    }
}

/// [NUEVO] Which books of a series to show, by download state.
///
/// A small glyph on the cover was the only signal that a book was downloaded, which is easy to miss when
/// most of a long series is not. This makes it a first-class filter, and lets the Downloads tab open a
/// series showing just what you have without sending you to a different tab.
public enum BookDownloadFilter: String, CaseIterable, Identifiable, Sendable {
    case all, downloaded, notDownloaded
    public var id: String { rawValue }

    var label: LocalizedStringKey {
        switch self {
        case .all: "All"
        case .downloaded: "Downloaded"
        case .notDownloaded: "Not downloaded"
        }
    }

    /// True when the offline store can answer this exactly, so the screen queries it instead of trimming a
    /// page of remote results — no network, and not subject to pagination.
    var isAnsweredByOfflineStore: Bool { self == .downloaded }

    /// The client-side fallback. Komga knows nothing about downloads, so this can never be a query
    /// condition; it trims a page after the fact, exactly like the privacy filter, which means a page can
    /// render fewer cards than the page size.
    func apply(to books: [SplashBook]) -> [SplashBook] {
        switch self {
        case .all: books
        case .downloaded: books.filter(\.downloaded)
        case .notDownloaded: books.filter { !$0.downloaded }
        }
    }
}

/// Port of `SeriesViewModel.kt` + `SeriesBooksState.kt` + `SeriesCollectionsState.kt`.
@MainActor
@Observable
public final class SeriesViewModel {
    public enum Tab: Hashable { case books, collections }

    public let seriesId: KomgaSeriesId
    public private(set) var state: LoadState<Void> = .uninitialized
    public private(set) var series: KomgaSeries?
    public var currentTab: Tab = .books

    public private(set) var books: [SplashBook] = [] {
        // A selection only ever covers what is on screen: paging, filtering or a reload must not leave
        // invisible books ticked for a later delete.
        didSet { selectedBookIds.formIntersection(books.map(\.id)) }
    }
    /// Batch mode: tapping a card ticks it instead of opening it. Leaving the mode drops the selection.
    public var isSelecting = false {
        didSet { if !isSelecting { selectedBookIds = [] } }
    }
    public private(set) var selectedBookIds: Set<KomgaBookId> = []
    public private(set) var isDeletingSelection = false
    public private(set) var currentPage = 1
    public private(set) var totalPages = 1
    /// Pages (most first), ties alphabetical, until the user picks something else.
    static let defaultSort = SortChain<BooksSortOption>(primary: .pagesDesc, secondary: .titleAsc)
    /// Remembered across series and launches. Internal: `SortChain` is a UI-layer type.
    var sort: SortChain<BooksSortOption>
    public var downloadFilter: BookDownloadFilter
    /// [NUEVO] Book-tag filter. Several tags read as OR, like the library's series-tag filter.
    public var selectedTags: Set<String> = []
    /// [NUEVO] First-letter filter on the book title, the same `ALL # A–Z` row the library has for series.
    public var letter: LetterFilter = .all
    public private(set) var availableTags: [String] = []
    public private(set) var collections: [KomgaCollection] = []
    public private(set) var actionError: String?

    private let api: any KomgaApi
    /// Reads the offline store directly. `.downloaded` is answered from here rather than by filtering a page
    /// of remote results, so it is exact, needs no network, and is not subject to pagination.
    private let offlineApi: (any KomgaApi)?
    private let authState: KomgaAuthenticationState
    private let settings: CommonSettingsRepository
    private let events: KomgaEventSource
    /// False when `api` is the offline store, whose `deleteBook` only drops the local download.
    private let allowsServerDelete: Bool
    private var eventTask: Task<Void, Never>?
    @ObservationIgnored private lazy var seriesReloader = ReloadScheduler(cooldown: .seconds(1)) { [weak self] in
        await self?.loadSeries()
    }
    @ObservationIgnored private lazy var booksReloader = ReloadScheduler(cooldown: .seconds(1)) { [weak self] in
        guard let self else { return }
        await self.reloadCurrentPage()
    }

    /// A provider, not a snapshot: re-read per fetch so unlocking takes effect without rebuilding the model.
    private let hiddenFilter: @MainActor () -> HiddenContentFilter
    private let hiddenChanges: @MainActor () -> AsyncStream<PrivacyState>
    private var hiddenTask: Task<Void, Never>?

    init(seriesId: KomgaSeriesId, api: any KomgaApi, authState: KomgaAuthenticationState,
         settings: CommonSettingsRepository, events: KomgaEventSource,
         offlineApi: (any KomgaApi)? = nil,
         downloadFilter: BookDownloadFilter = .all,
         allowsServerDelete: Bool = true,
         hiddenFilter: @escaping @MainActor () -> HiddenContentFilter = { .disabled },
         hiddenChanges: @escaping @MainActor () -> AsyncStream<PrivacyState> = { noHiddenChanges }) {
        self.seriesId = seriesId
        self.api = api
        self.offlineApi = offlineApi
        self.downloadFilter = downloadFilter
        self.authState = authState
        self.settings = settings
        sort = Self.rememberedSort(settings)
        self.events = events
        self.allowsServerDelete = allowsServerDelete
        self.hiddenFilter = hiddenFilter
        self.hiddenChanges = hiddenChanges
    }

    public var library: KomgaLibrary? { series.flatMap { s in authState.libraries.first { $0.id == s.libraryId } } }
    public var cardWidth: CGFloat { CGFloat(settings.value.cardWidth) }

    /// Deleting a file is an ADMIN-only Komga call; other roles never see the action.
    public var canDelete: Bool { allowsServerDelete && (authState.authenticatedUser?.isAdmin ?? false) }

    public func initialize() async {
        guard state.isUninitialized else { return }
        eventTask = listen(to: events) { [weak self] event in self?.handle(event) }
        // Hiding a book from its context menu must drop it from the list straight away — the Hide action is
        // available while locked, so this is the ordinary path, not an edge case.
        hiddenTask = listenHidden(to: hiddenChanges) { [weak self] in
            guard let self else { return }
            await self.loadSeries()
            await self.reloadCurrentPage()
        }
        await loadSeries()
        async let books: Void = loadBooks(page: 1)
        async let collections: Void = loadCollections()
        async let tags: Void = loadTags()
        _ = await (books, collections, tags)
    }

    /// Pull-to-refresh / retry: starts over from the first page.
    public func reload() async {
        await loadSeries()
        await loadBooks(page: 1)
    }

    /// After a mutation (delete, mark read…): same data refresh, but the reader stays on their page.
    func refreshInPlace() async {
        await loadSeries()
        await reloadCurrentPage()
    }

    private func reloadCurrentPage() async {
        await PagePreservingReload.run(
            page: currentPage, totalPages: { self.totalPages }, load: { await self.loadBooks(page: $0) })
    }

    public func onPageChange(_ page: Int) async { await loadBooks(page: page) }
    private static func rememberedSort(_ settings: CommonSettingsRepository) -> SortChain<BooksSortOption> {
        SortChain(saved: settings.value.bookSort, default: defaultSort)
    }

    /// A screen left on the navigation stack picks up a sort chosen on a screen opened after it.
    func restoreRememberedSort() { sort = Self.rememberedSort(settings) }

    public func onSortChange() async {
        settings.remember(sort, in: \.bookSort)
        await loadBooks(page: 1)
    }
    public func onDownloadFilterChange() async { await loadBooks(page: 1) }
    public func onTagFilterChange() async { await loadBooks(page: 1) }
    public func onLetterChange() async { await loadBooks(page: 1) }

    public func toggleTag(_ tag: String) {
        if selectedTags.contains(tag) { selectedTags.remove(tag) } else { selectedTags.insert(tag) }
    }

    // MARK: SeriesMenuActions

    public func markAsRead() async { await perform { try await $0.seriesApi.markAsRead(self.seriesId) } }
    public func markAsUnread() async { await perform { try await $0.seriesApi.markAsUnread(self.seriesId) } }
    public func markBookRead(_ book: SplashBook) async {
        await perform { try await $0.bookApi.markReadProgress(book.id, request: .init(completed: true)) }
    }
    public func markBookUnread(_ book: SplashBook) async {
        await perform { try await $0.bookApi.deleteReadProgress(book.id) }
    }

    /// Deletes the file on the server and empties the library trash; the `bookDeleted` event refreshes the list.
    public func deleteBook(_ book: SplashBook) async {
        guard canDelete else { return }
        await perform { try await ServerFileDeleter.deleteAndEmptyTrash(BookTarget(book: book), api: $0, events: self.events) }
    }

    // MARK: Series admin (rename / delete the whole series)

    private var seriesActions: SeriesAdminActions { SeriesAdminActions(api: api, events: events) }

    public func renameSeries(_ series: KomgaSeries, to title: String) async {
        actionError = nil
        do {
            try await seriesActions.rename(series, to: title)
            await loadSeries()
        } catch {
            if !error.isCancellation { actionError = error.localizedDescription }
        }
    }

    /// Returns true when the series is gone from the server, so the screen can leave.
    public func deleteSeries(_ series: KomgaSeries) async -> Bool {
        guard canDelete else { return false }
        actionError = nil
        let outcome = await ServerFileDeleter.outcome { try await self.seriesActions.delete(series) }
        actionError = outcome.message
        return outcome.isGone
    }

    // MARK: Batch selection

    public var selectedBooks: [SplashBook] { books.filter { selectedBookIds.contains($0.id) } }

    public func toggleSelection(_ book: SplashBook) {
        if selectedBookIds.contains(book.id) { selectedBookIds.remove(book.id) } else { selectedBookIds.insert(book.id) }
    }

    public func selectAllOnPage() { selectedBookIds = Set(books.map(\.id)) }

    /// Deletes every selected book's file on the server; failures are listed in `actionError` while the
    /// books that did go are removed from the list.
    public func deleteSelected() async {
        let targets = selectedBooks
        guard canDelete, !targets.isEmpty, !isDeletingSelection else { return }
        isDeletingSelection = true
        actionError = nil
        defer { isDeletingSelection = false }
        let result = await ServerFileDeleter.delete(targets.map(BookTarget.init(book:)), api: api, events: events)
        isSelecting = false
        await refreshInPlace()
        actionError = result.errorSummary
    }

    private func perform(_ action: @escaping (any KomgaApi) async throws -> Void) async {
        do {
            actionError = nil
            try await action(api)
            await refreshInPlace()
        } catch {
            if !error.isCancellation { actionError = error.localizedDescription }
        }
    }

    // MARK: Loading

    private func loadSeries() async {
        if series == nil { state = .loading }
        do {
            var loaded = try await api.seriesApi.getOneSeries(seriesId)
            // A detail screen bypasses every listing, so it refuses a hidden series itself — reached by a
            // stale navigation stack, or by locking while viewing one. Same 404 the server gives for a
            // series that does not exist: no separate "this is private" state, which would confirm to a
            // snooper that there is something here.
            guard !hiddenFilter().isHidden(series: loaded) else {
                series = nil
                books = []
                throw KomgaAPIError.httpStatus(code: 404, body: Data())
            }
            loaded.metadata.tags.sort()  // `withSortedTags()`
            loaded.metadata.genres.sort()
            series = loaded
            state = .success(())
        } catch {
            if !error.isCancellation { state = .error(error) }
        }
    }

    func loadBooks(page: Int) async {
        do {
            let hidden = hiddenFilter()
            // `BookCondition` can exclude both libraries and whole series, so the only thing left for the
            // client-side guard here is an individually hidden *book* — pagination stays exact otherwise.
            var conditions: [BookCondition] = [.seriesId(.isEqualTo(seriesId))] + hidden.bookConditions
            if !selectedTags.isEmpty {
                conditions.append(.anyOf(selectedTags.sorted().map { .tag(.isEqualTo($0)) }))
            }
            if let letterCondition = letter.bookCondition {
                conditions.append(letterCondition)
            }
            let search = KomgaBookSearch(condition: .allOf(conditions))

            let filter = downloadFilter
            if filter.isAnsweredByOfflineStore, let offlineApi {
                // The offline store holds exactly the downloaded books. Unpaged because the count is bounded
                // by what the user chose to download, and it needs no network.
                let result = try await offlineApi.bookApi.getBookList(
                    search: search, pageRequest: KomgaPageRequest(sort: sort.komgaSort, unpaged: true))
                books = hidden.visible(result.content)
                currentPage = 1
                totalPages = 1
                return
            }

            let result = try await api.bookApi.getBookList(
                search: search,
                pageRequest: KomgaPageRequest(
                    pageIndex: page - 1, size: settings.value.bookPageLoadSize, sort: sort.komgaSort))
            // `apply` also covers `.downloaded` when no offline store was supplied (previews, tests), so the
            // filter is never silently ignored. The server's `totalPages` is kept either way, so trimming a
            // page never makes the tail unreachable.
            books = filter.apply(to: hidden.visible(result.content))
            currentPage = result.number + 1
            totalPages = max(result.totalPages, 1)
        } catch {
            if !error.isCancellation { actionError = error.localizedDescription }
        }
    }

    private func loadCollections() async {
        collections = (try? await api.seriesApi.getAllCollectionsBySeries(seriesId)) ?? []
    }

    /// Book tags of *this* series, for the filter menu. Nothing to scope for privacy: the screen is already
    /// one series, and a hidden series is never reachable.
    private func loadTags() async {
        let tags = (try? await api.referentialApi.getBookTags(
            seriesId: seriesId, readListId: nil, libraryIds: [])) ?? []
        availableTags = tags.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        selectedTags.formIntersection(availableTags)
    }

    private func handle(_ event: KomgaEvent) {
        switch event {
        case .seriesChanged(let p) where p.seriesId == seriesId:
            seriesReloader.request()
        case .bookAdded(let p), .bookChanged(let p), .bookDeleted(let p):
            if p.seriesId == seriesId { booksReloader.request() }
        case .readProgressChanged(let p), .readProgressDeleted(let p):
            if books.contains(where: { $0.id == p.bookId }) { booksReloader.request() }
        case .readProgressSeriesChanged(let p) where p.seriesId == seriesId:
            seriesReloader.request()
        default: break
        }
    }
}

/// Port of `SeriesScreen.kt` / `series/view`.
struct SeriesScreen: View {
    @State var model: SeriesViewModel
    @Environment(\.offlineController) private var offline
    let navigate: (Destination) -> Void
    let onRead: (ReadRequest) -> Void
    /// Called once the series no longer exists on the server, so the owner can leave this screen.
    var onDeleted: () -> Void = {}
    /// The book whose server-side delete is awaiting confirmation.
    @State private var pendingDelete: SplashBook?
    @State private var renamingSeries: KomgaSeries?
    @State private var deletingSeries: KomgaSeries?
    @State private var confirmBatchDelete = false
    @State private var confirmBatchRemoveDownloads = false

    var body: some View {
        Group {
            switch model.state {
            case .error(let error) where model.series == nil:
                ScreenErrorView(error: error, retry: { Task { await model.reload() } })
            case _ where model.series == nil:
                ProgressView()
            default:
                if let series = model.series { content(series) }
            }
        }
        .navigationTitle(model.series?.metadata.title ?? "")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await model.initialize() }
        .refreshable { await model.reload() }
    }

    /// The model's admin check, minus offline mode: there the store's delete only drops local downloads, so
    /// a "delete from server" action would be a lie.
    private var canDeleteHere: Bool { model.canDelete && offline?.isOfflineMode != true }

    private var pageBar: some View {
        PaginationBar(currentPage: model.currentPage, totalPages: model.totalPages) { page in
            Task { await model.onPageChange(page) }
        }
    }

    private func content(_ series: KomgaSeries) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SeriesHeader(series: series, library: model.library, navigate: navigate)
                    .padding(.horizontal)
                if let error = model.actionError {
                    Text(error).foregroundStyle(.red).font(.footnote).padding(.horizontal)
                }
                if !model.collections.isEmpty {
                    Picker("Section", selection: $model.currentTab) {
                        Text("Books").tag(SeriesViewModel.Tab.books)
                        Text("Collections").tag(SeriesViewModel.Tab.collections)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)
                }
                switch model.currentTab {
                case .books:
                    AlphabeticalNavigationBar(selection: $model.letter)
                    Picker("Show", selection: $model.downloadFilter) {
                        ForEach(BookDownloadFilter.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)
                    // Above and below the grid so a page can be changed from either edge.
                    pageBar
                    CardGrid(items: model.books, cardWidth: model.cardWidth) { book in
                        Button {
                            if model.isSelecting { model.toggleSelection(book) } else { navigate(.book(book.id)) }
                        } label: {
                            BookCard(book: book)
                                .overlay(alignment: .topLeading) { selectionBadge(for: book) }
                        }
                        .buttonStyle(.plain)
                        .contextMenu { if !model.isSelecting { bookMenu(book) } }
                    }
                    pageBar
                case .collections:
                    CardGrid(items: model.collections, cardWidth: model.cardWidth) { item in
                        Button { navigate(.collection(item.id)) } label: { CollectionCard(collection: item) }
                            .buttonStyle(.plain)
                    }
                }
            }
            .padding(.vertical)
        }
        .toolbar {
            if model.currentTab == .books, !model.books.isEmpty {
                Button(model.isSelecting ? "Done" : "Select") { model.isSelecting.toggle() }
            }
            if !model.isSelecting, let next = nextBook {
                Button { onRead(ReadRequest(book: next)) } label: { Label("Read", systemImage: "book") }
            }
            Menu {
                SortChainMenu(chain: $model.sort)
            } label: {
                Label("Filters", systemImage: "arrow.up.arrow.down")
            }
            Menu {
                Button("Mark as read") { Task { await model.markAsRead() } }
                Button("Mark as unread") { Task { await model.markAsUnread() } }
                if let offline, !offline.isOfflineMode {
                    Divider()
                    Button { offline.download(series: model.seriesId) } label: {
                        Label("Download series", systemImage: "arrow.down.circle")
                    }
                    if model.books.contains(where: \.downloaded) {
                        Button("Delete downloaded books", role: .destructive) { offline.delete(series: model.seriesId) }
                    }
                }
                if !model.availableTags.isEmpty {
                    Divider()
                    tagFilterMenu
                }
                HideMenuButton(target: .series(model.seriesId))
                if canDeleteHere, let series = model.series {
                    Divider()
                    Button { renamingSeries = series } label: { Label("Rename…", systemImage: "pencil") }
                    Button(role: .destructive) { deletingSeries = series } label: {
                        Label("Delete series", systemImage: "trash")
                    }
                }
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
        }
        .confirmationDialog(
            pendingDelete.map(BookDeleteDialog.title(for:)) ?? "",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible, presenting: pendingDelete
        ) { book in
            Button(BookDeleteDialog.confirm, role: .destructive) { Task { await model.deleteBook(book) } }
        } message: { _ in
            Text(BookDeleteDialog.warning)
        }
        .toolbar { if model.isSelecting { selectionBar } }
        .seriesAdminDialogs(
            renaming: $renamingSeries, deleting: $deletingSeries,
            onRename: { series, title in Task { await model.renameSeries(series, to: title) } },
            onDelete: { series in Task { if await model.deleteSeries(series) { onDeleted() } } })
        .confirmationDialog(
            BookDeleteDialog.title(count: model.selectedBookIds.count), isPresented: $confirmBatchDelete,
            titleVisibility: .visible
        ) {
            Button(BookDeleteDialog.confirm, role: .destructive) { Task { await model.deleteSelected() } }
        } message: {
            Text(BookDeleteDialog.warning)
        }
        .confirmationDialog(
            "Remove downloaded copies?", isPresented: $confirmBatchRemoveDownloads, titleVisibility: .visible
        ) {
            Button("Remove downloads", role: .destructive) {
                offline?.delete(books: model.selectedBooks.filter(\.downloaded).map(\.id))
                model.isSelecting = false
            }
        } message: {
            Text("Only the copies on this device are removed. The books stay on the server.")
        }
        .onChange(of: model.sort) { Task { await model.onSortChange() } }
        .onAppear { model.restoreRememberedSort() }
        .onChange(of: model.downloadFilter) { Task { await model.onDownloadFilterChange() } }
        .onChange(of: model.selectedTags) { Task { await model.onTagFilterChange() } }
        .onChange(of: model.letter) { Task { await model.onLetterChange() } }
    }

    @ViewBuilder private func selectionBadge(for book: SplashBook) -> some View {
        if model.isSelecting {
            Image(systemName: model.selectedBookIds.contains(book.id) ? "checkmark.circle.fill" : "circle")
                .font(.title2)
                .foregroundStyle(.white, model.selectedBookIds.contains(book.id) ? Color.accentColor : .black.opacity(0.4))
                .padding(6)
        }
    }

    #if os(iOS)
    private static let selectionBarPlacement = ToolbarItemPlacement.bottomBar
    #else
    private static let selectionBarPlacement = ToolbarItemPlacement.automatic
    #endif

    /// Bottom bar of batch mode. Server delete is admin-only and never offered on the offline store;
    /// removing downloads only needs a downloaded book in the selection.
    @ToolbarContentBuilder private var selectionBar: some ToolbarContent {
        ToolbarItemGroup(placement: Self.selectionBarPlacement) {
            if model.isDeletingSelection {
                ProgressView()
            } else {
                Button("Select all") { model.selectAllOnPage() }
                Spacer()
                // [NUEVO] Only books that are missing or outdated locally; current copies are not re-transferred.
                let downloadable = model.selectedBooks.filter(\.needsDownload).map(\.id)
                if let offline, !offline.isOfflineMode, !downloadable.isEmpty {
                    Button("Download (\(downloadable.count))") {
                        offline.download(books: downloadable)
                        model.isSelecting = false
                    }
                }
                let downloadedCount = model.selectedBooks.filter(\.downloaded).count
                if offline != nil, downloadedCount > 0 {
                    Button("Remove downloads (\(downloadedCount))") { confirmBatchRemoveDownloads = true }
                }
                if canDeleteHere {
                    Button("Delete (\(model.selectedBookIds.count))", role: .destructive) { confirmBatchDelete = true }
                        .disabled(model.selectedBookIds.isEmpty)
                }
            }
        }
    }

    private var tagFilterMenu: some View {
        Menu {
            if !model.selectedTags.isEmpty {
                Button("Clear tags") { model.selectedTags = [] }
                Divider()
            }
            ForEach(model.availableTags, id: \.self) { tag in
                Button { model.toggleTag(tag) } label: {
                    if model.selectedTags.contains(tag) {
                        Label(tag, systemImage: "checkmark")
                    } else {
                        Text(tag)
                    }
                }
            }
        } label: {
            Label("Tags", systemImage: model.selectedTags.isEmpty
                ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
    }

    /// First unfinished book on the current page (Kotlin's "read" shortcut picks the in-progress/unread one).
    private var nextBook: SplashBook? {
        model.books.first { $0.readProgress?.completed != true }
    }

    @ViewBuilder private func bookMenu(_ book: SplashBook) -> some View {
        Button { onRead(ReadRequest(book: book)) } label: { Label("Read", systemImage: "book") }
        if let offline, !offline.isOfflineMode {
            if book.downloaded {
                Button("Delete download", role: .destructive) { offline.delete(book: book.id) }
            } else {
                Button { offline.download(book: book.id) } label: { Label("Download", systemImage: "arrow.down.circle") }
            }
        }
        if book.readProgress?.completed == true {
            Button("Mark as unread") { Task { await model.markBookUnread(book) } }
        } else {
            Button("Mark as read") { Task { await model.markBookRead(book) } }
        }
        HideMenuButton(
            target: .book(book.id), downloadedBook: book,
            onDeleteDownload: offline.map { controller in { controller.delete(book: book.id) } })
        if canDeleteHere {
            Divider()
            Button(role: .destructive) { pendingDelete = book } label: {
                Label("Delete book", systemImage: "trash")
            }
        }
    }
}

/// Series metadata block (`SeriesContent` header: cover, status, counts, summary, chips).
struct SeriesHeader: View {
    let series: KomgaSeries
    let library: KomgaLibrary?
    let navigate: (Destination) -> Void
    @State private var summaryExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 16) {
                ThumbnailView(.seriesDefault(series.id))
                    .aspectRatio(0.703, contentMode: .fit)
                    .frame(width: 130)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 6) {
                    Text(series.metadata.title).font(.title2.bold())
                    if let library { Text(library.name).foregroundStyle(.secondary) }
                    HStack {
                        Text(series.metadata.status.rawValue.capitalized)
                            .font(.caption.bold())
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(.tint.opacity(0.15), in: Capsule())
                        if let direction = series.metadata.readingDirection {
                            Text(direction.rawValue.replacingOccurrences(of: "_", with: " ").capitalized)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Text("\(series.booksCount) books · \(series.booksUnreadCount) unread")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if !series.metadata.publisher.isEmpty {
                        Text(series.metadata.publisher).font(.subheadline)
                    }
                    if let year = series.releaseYear { Text(verbatim: String(year)).font(.subheadline) }
                }
            }
            let summary = series.metadata.summary.isEmpty ? series.booksMetadata.summary : series.metadata.summary
            if !summary.isEmpty {
                Text(summary)
                    .lineLimit(summaryExpanded ? nil : 4)
                    .onTapGesture { summaryExpanded.toggle() }
            }
            // Tags and genres browse; authors do not — there is no author destination.
            ChipRow(title: "Genres", values: series.metadata.genres) { navigate(.facet(.genre($0))) }
            ChipRow(title: "Tags", values: series.metadata.tags) { navigate(.facet(.tag($0))) }
            ChipRow(title: "Authors", values: Array(Set(series.booksMetadata.authors.map(\.name))).sorted())
        }
    }
}
