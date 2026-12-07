import SwiftUI

@MainActor
@Observable
final class HomeModel {
    private(set) var shelves: [Shelf] = []
    /// The songs the page leads with: the feed's first shelf of songs, or
    /// the top chart's when it has none.
    private(set) var quickPicks: [Track] = []
    private(set) var charts: [PlaylistItem] = []
    /// Each chart's first three songs, by its ID, as they come; none for
    /// one that didn't.
    private(set) var chartTops: [String: [Track]] = [:]
    private(set) var error: Error?
    private(set) var loading = false
    private var next: String?
    private var page = 1

    var canLoadMore: Bool { next != nil }
    var isEmpty: Bool { shelves.isEmpty && quickPicks.isEmpty && charts.isEmpty }

    func loadIfNeeded() async {
        guard isEmpty, !loading else { return }
        await reload()
    }

    func reload() async {
        loading = true
        defer { loading = false }
        async let feed = loadFeed()
        async let charts: Void = loadCharts()
        let picked = await feed
        await charts
        guard !picked, let top = self.charts.first,
              let page = try? await YTMusic.playlist(top.id) else { return }
        quickPicks = Array(page.tracks.filter { !$0.unplayable }.prefix(20))
    }

    /// The feed's first pages; whether a shelf of songs among them went up
    /// top as the quick picks.
    private func loadFeed() async -> Bool {
        do {
            let home = try await YTMusic.home()
            shelves = home.shelves
            next = home.next
            page = 1
            error = nil
            if promoteQuickPicks() { return true }
            // The first page is short; the rest of the feed comes behind it.
            await loadMore()
            return promoteQuickPicks()
        } catch {
            if isEmpty, !error.isCancellation { self.error = error }
            return false
        }
    }

    /// The first shelf of songs a row each leaves the feed for the top of
    /// the page, as YouTube Music's own quick picks do.
    private func promoteQuickPicks() -> Bool {
        guard let i = shelves.firstIndex(where: { $0.style == .rows && $0.tracks.contains { !$0.unplayable } }) else { return false }
        quickPicks = shelves[i].tracks.filter { !$0.unplayable }
        shelves.remove(at: i)
        return true
    }

    private func loadCharts() async {
        guard let fresh = try? await YTMusic.charts() else { return }
        charts = fresh
        chartTops = [:]
    }

    /// A chart's first three songs, fetched once its card shows.
    func loadTop(of chart: PlaylistItem) async {
        guard chartTops[chart.id] == nil else { return }
        do {
            chartTops[chart.id] = Array(try await YTMusic.playlist(chart.id).tracks.prefix(3))
        } catch {
            // Scrolled away: asked again when it shows again.
            if !error.isCancellation { chartTops[chart.id] = [] }
        }
    }

    func loadMore() async {
        guard let token = next else { return }
        next = nil
        guard let more = try? await YTMusic.homeMore(token, page: page) else { return }
        page += 1
        let ids = Set(shelves.map(\.id))
        shelves += more.shelves.filter { !ids.contains($0.id) }
        next = more.next
    }
}

struct HomeView: View {
    @State private var model = HomeModel()
    @Environment(Router.self) private var router

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.homePath) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 30) {
                    if !model.quickPicks.isEmpty {
                        QuickPicksCard(tracks: model.quickPicks)
                    }
                    if !model.charts.isEmpty {
                        ChartsShelf(model: model)
                    }
                    ForEach(model.shelves) { shelf in
                        ShelfView(shelf: shelf)
                    }
                    if model.canLoadMore {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .task { await model.loadMore() }
                    }
                }
                .padding(.vertical, 8)
            }
            .overlay {
                if model.isEmpty {
                    LoadStateView(error: model.error) { await model.reload() }
                }
            }
            .refreshable { await model.reload() }
            .navigationTitle("首页")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("设置", systemImage: "gearshape") { router.showsSettings = true }
                }
            }
            .musicDestinations()
        }
        .task { await model.loadIfNeeded() }
        .onReceive(NotificationCenter.default.publisher(for: .catalogChanged)) { _ in
            Task { await model.reload() }
        }
    }
}
