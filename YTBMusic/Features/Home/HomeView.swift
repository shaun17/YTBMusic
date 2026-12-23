import SwiftUI

@MainActor
@Observable
final class HomeModel {
    private(set) var shelves: [Shelf] = []
    /// The songs the page leads with: the feed's first shelf of songs, or
    /// the top chart's when it has none.
    private(set) var quickPicks: [Track] = []
    /// The charts of each country chosen in Settings, in its order.
    private(set) var charts: [CountryCharts] = []
    /// The moods and the genres, to play as channels.
    private(set) var channelGroups: [ChannelGroup] = []
    /// A cover for each channel, by its ID, as they come.
    private(set) var channelCovers: [String: StationCover] = [:]
    /// The covers channels show, so that no two show the same.
    @ObservationIgnored private var shownCovers: Set<String> = []
    private(set) var error: Error?
    private(set) var loading = false
    private var next: String?
    private var page = 1

    var canLoadMore: Bool { next != nil }
    var isEmpty: Bool { shelves.isEmpty && quickPicks.isEmpty && charts.isEmpty && channelGroups.isEmpty }

    func loadIfNeeded() async {
        guard isEmpty, !loading else { return }
        await reload()
    }

    func reload() async {
        loading = true
        defer { loading = false }
        async let feed = loadFeed()
        async let charts: Void = loadCharts()
        async let channels: Void = loadChannels()
        let picked = await feed
        await charts
        await channels
        guard !picked, let top = self.charts.first?.charts.first,
              let page = try? await YTMusic.playlist(top.id) else { return }
        quickPicks = Array(HomeFilter.tracks(page.tracks).filter { !$0.unplayable }.prefix(20))
    }

    /// The feed's first pages; whether a shelf of songs among them went up
    /// top as the quick picks.
    private func loadFeed() async -> Bool {
        do {
            let home = try await YTMusic.home()
            shelves = HomeFilter.shelves(home.shelves)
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

    private func loadChannels() async {
        guard let groups = try? await YTMusic.channelGroups() else { return }
        channelGroups = HomeFilter.groups(groups)
        channelCovers = [:]
        shownCovers = []
    }

    /// Each chosen country's charts, fetched together. Those that fail
    /// are left out; when all do, what was shown stays.
    /// Called again as the choice changes.
    func loadCharts() async {
        let countries = YTMusic.chartCountries
        let fetched = await withTaskGroup(of: (Int, [PlaylistItem]?).self) { group in
            for (i, country) in countries.enumerated() {
                group.addTask { (i, try? await YTMusic.charts(in: country)) }
            }
            var all = [[PlaylistItem]?](repeating: nil, count: countries.count)
            for await (i, charts) in group { all[i] = charts }
            return all
        }
        // Chosen again meanwhile: the later fetch shows its own.
        guard countries == YTMusic.chartCountries else { return }
        let fresh = zip(countries, fetched).compactMap { country, charts in
            charts.map { CountryCharts(country: country, charts: $0) }
        }
        if !fresh.isEmpty { charts = fresh }
    }

    /// A channel's cover, chosen once its card shows: the first of its
    /// first few playlists' that fills the card without words and without
    /// much enlarging, else the one that comes nearest; none another channel
    /// shows. Scrolled away first, it is chosen when it shows again.
    func loadCover(of channel: Channel) async {
        guard channelCovers[channel.id] == nil else { return }
        let pics: [String]
        do {
            pics = try await YTMusic.channelPlaylists(channel).compactMap(\.thumbnail)
        } catch {
            if !error.isCancellation { channelCovers[channel.id] = StationCover.none }
            return
        }
        let size = StationCard.size
        var best: StationCover?
        for pic in pics.prefix(8) where !shownCovers.contains(pic) {
            guard let cover = await StationCover.read(pic) else { continue }
            guard !Task.isCancelled else { return }
            guard !shownCovers.contains(pic) else { continue }
            // Words found on it first, then less enlarged.
            if let b = best, b.titled && !cover.titled || b.titled == cover.titled && b.zoom(size) <= cover.zoom(size) { continue }
            best = cover
            if cover.titled, cover.zoom(size) <= 1.45 { break }
        }
        guard !Task.isCancelled, channelCovers[channel.id] == nil else { return }
        if let pic = best?.pic { shownCovers.insert(pic) }
        channelCovers[channel.id] = best ?? StationCover.none
    }

    func loadMore() async {
        guard let token = next else { return }
        next = nil
        guard let more = try? await YTMusic.homeMore(token, page: page) else { return }
        page += 1
        let ids = Set(shelves.map(\.id))
        shelves += HomeFilter.shelves(more.shelves).filter { !ids.contains($0.id) }
        next = more.next
    }
}

/// One country's charts, as Home shows them in a row.
struct CountryCharts: Identifiable {
    let country: String
    let charts: [PlaylistItem]
    var id: String { country }
}

struct HomeView: View {
    @State private var model = HomeModel()
    @Environment(Router.self) private var router
    @AppStorage(Regions.chartsKey) private var chartCountries = ""

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.homePath) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 30) {
                    if !model.quickPicks.isEmpty {
                        ShelfView(shelf: Shelf(id: "quick-picks", title: "快速精选", items: model.quickPicks.map(MusicItem.track), style: .rows))
                    }
                    if let moods = model.channelGroups.first {
                        StationsShelf(title: "心情电台", channels: moods.channels, model: model)
                    }
                    ForEach(model.charts) { country in
                        // Named by country once there are more than one.
                        let title = model.charts.count > 1 ? Regions.name(country.country) + "排行榜" : "排行榜"
                        ShelfView(shelf: Shelf(id: "charts-" + country.country, title: title, items: country.charts.map(MusicItem.playlist), style: .cards))
                    }
                    ForEach(model.channelGroups.dropFirst()) { group in
                        StationsShelf(title: group.title == "流派" ? "流派电台" : group.title, channels: group.channels, model: model)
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
        .onChange(of: chartCountries) {
            Task { await model.loadCharts() }
        }
    }
}
