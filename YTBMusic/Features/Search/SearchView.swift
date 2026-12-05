import SwiftUI

@MainActor
@Observable
final class SearchModel {
    var query = ""
    var filter: SearchFilter = .all
    /// The query the results are for, once one is sent.
    private(set) var submitted: String?
    private(set) var page: SearchPage?
    private(set) var error: Error?
    private(set) var searching = false
    private(set) var suggestions: [String] = []
    private(set) var suggestedItems: [MusicItem] = []
    private(set) var history: [String] = UserDefaults.standard.stringArray(forKey: "searchHistory") ?? []
    private var loadingMore = false

    var showsResults: Bool { submitted != nil && submitted == query.trimmingCharacters(in: .whitespaces) }

    func submit(_ q: String? = nil) async {
        if let q { query = q }
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        submitted = q
        remember(q)
        await run()
    }

    func setFilter(_ f: SearchFilter) async {
        guard f != filter else { return }
        filter = f
        await run()
    }

    private func run() async {
        guard let q = submitted else { return }
        let f = filter
        searching = true
        error = nil
        page = nil
        defer { searching = false }
        do {
            let result = try await YTMusic.search(q, filter: f)
            guard q == submitted, f == filter else { return }
            page = result
        } catch {
            guard q == submitted, f == filter, !error.isCancellation else { return }
            self.error = error
        }
    }

    func loadMore() async {
        guard !loadingMore, let token = page?.continuation, var shelf = page?.shelves.last else { return }
        loadingMore = true
        defer { loadingMore = false }
        let q = submitted
        guard let more = try? await YTMusic.searchMore(token), q == submitted else { return }
        let ids = Set(shelf.items.map(\.id))
        shelf.items += more.items.filter { !ids.contains($0.id) }
        page?.shelves[page!.shelves.count - 1] = shelf
        page?.continuation = more.next
    }

    func suggest() async {
        let q = query
        guard !q.trimmingCharacters(in: .whitespaces).isEmpty else {
            suggestions = []
            suggestedItems = []
            return
        }
        try? await Task.sleep(for: .milliseconds(180))
        guard !Task.isCancelled, q == query,
              let s = try? await YTMusic.suggestions(q), q == query
        else { return }
        suggestions = s.queries
        suggestedItems = s.items
    }

    private func remember(_ q: String) {
        history.removeAll { $0 == q }
        history.insert(q, at: 0)
        history = Array(history.prefix(20))
        UserDefaults.standard.set(history, forKey: "searchHistory")
    }

    func forget(_ q: String) {
        history.removeAll { $0 == q }
        UserDefaults.standard.set(history, forKey: "searchHistory")
    }

    func clearHistory() {
        history = []
        UserDefaults.standard.removeObject(forKey: "searchHistory")
    }
}

struct SearchView: View {
    @State private var model = SearchModel()
    @Environment(Router.self) private var router
    @Environment(Player.self) private var player

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.searchPath) {
            content
                .navigationTitle("搜索")
                .searchable(text: $model.query, prompt: "歌曲、歌手、专辑、歌单")
                .searchSuggestions { suggestionList }
                .onSubmit(of: .search) { Task { await model.submit() } }
                .task(id: model.query) { await model.suggest() }
                .onChange(of: router.pendingSearch, initial: true) { _, q in
                    guard let q else { return }
                    router.pendingSearch = nil
                    // Not tied to the change: clearing it mustn't cancel the search.
                    Task { await model.submit(q) }
                }
                .musicDestinations()
        }
    }

    @ViewBuilder private var content: some View {
        if model.showsResults {
            results
        } else if model.history.isEmpty {
            ContentUnavailableView("找点想听的", systemImage: "magnifyingglass", description: Text("搜索歌曲、歌手、专辑或歌单"))
        } else {
            List {
                Section {
                    ForEach(model.history, id: \.self) { q in
                        Button {
                            Task { await model.submit(q) }
                        } label: {
                            Label(q, systemImage: "clock.arrow.circlepath")
                                .foregroundStyle(.primary)
                        }
                        .swipeActions { Button("删除", role: .destructive) { model.forget(q) } }
                    }
                } header: {
                    HStack {
                        Text("最近搜索")
                        Spacer()
                        Button("清除") { model.clearHistory() }
                            .font(.footnote)
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    @ViewBuilder private var suggestionList: some View {
        if !model.showsResults {
            ForEach(model.suggestions, id: \.self) { q in
                Label(q, systemImage: "magnifyingglass")
                    .searchCompletion(q)
            }
            ForEach(model.suggestedItems) { item in
                suggestedItem(item)
            }
        }
    }

    @ViewBuilder private func suggestedItem(_ item: MusicItem) -> some View {
        switch item {
        case .track(let t):
            Button {
                player.startRadio(from: t)
            } label: {
                HStack(spacing: 10) {
                    ArtworkView(url: t.artwork(120), cornerRadius: 4).frame(width: 36, height: 36)
                    VStack(alignment: .leading) {
                        Text(t.title).lineLimit(1)
                        Text(t.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        default:
            if let route = Route(item) {
                Button {
                    router.open(route)
                } label: {
                    HStack(spacing: 10) {
                        ArtworkView(url: Artwork.url(item.thumbnail, size: 120), cornerRadius: 4, circle: route.isArtist)
                            .frame(width: 36, height: 36)
                        VStack(alignment: .leading) {
                            Text(item.title).lineLimit(1)
                            Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
            }
        }
    }

    private var results: some View {
        List {
            Section {
                if let top = model.page?.top {
                    TopResultCard(item: top)
                        .listRowSeparator(.hidden)
                }
                if let page = model.page {
                    ForEach(page.shelves) { shelf in
                        ForEach(shelf.items) { item in
                            ItemRow(item: item) { player.startRadio(from: $0) }
                        }
                    }
                    if page.continuation != nil {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .task { await model.loadMore() }
                    } else if page.shelves.isEmpty, page.top == nil {
                        ContentUnavailableView.search(text: model.submitted ?? "")
                    }
                } else if let error = model.error {
                    ContentUnavailableView("搜索失败", systemImage: "exclamationmark.triangle", description: Text(error.localizedDescription))
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                        .listRowSeparator(.hidden)
                }
            } header: {
                FilterBar(selection: model.filter) { f in Task { await model.setFilter(f) } }
            }
        }
        .listStyle(.plain)
    }
}

private extension Route {
    var isArtist: Bool {
        if case .artist = self { true } else { false }
    }
}

struct FilterBar: View {
    let selection: SearchFilter
    let select: (SearchFilter) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SearchFilter.allCases) { f in
                    Button(f.label) { select(f) }
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .foregroundStyle(f == selection ? Color(.systemBackground) : .primary)
                        .background(f == selection ? Color.primary : Color(.secondarySystemFill), in: .capsule)
                        .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 6)
        }
        .scrollClipDisabled()
    }
}

/// The result a search leads with, larger than the rest.
struct TopResultCard: View {
    let item: MusicItem

    @Environment(Player.self) private var player
    @Environment(Router.self) private var router

    var body: some View {
        HStack(spacing: 14) {
            ArtworkView(url: Artwork.url(item.thumbnail, size: 300), cornerRadius: 8, circle: isArtist)
                .frame(width: 84, height: 84)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.title3.bold()).lineLimit(2)
                Text(item.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 10) {
                    switch item {
                    case .track(let t):
                        Button("播放", systemImage: "play.fill") { player.startRadio(from: t) }
                    case .artist(let a):
                        Button("查看", systemImage: "chevron.right") { router.open(.artist(a.id)) }
                    default:
                        if let route = Route(item) {
                            Button("查看", systemImage: "chevron.right") { router.open(route) }
                        }
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture {
            if let route = Route(item) { router.open(route) }
        }
    }

    private var isArtist: Bool {
        if case .artist = item { true } else { false }
    }
}
