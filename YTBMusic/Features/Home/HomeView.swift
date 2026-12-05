import SwiftUI

@MainActor
@Observable
final class HomeModel {
    private(set) var shelves: [Shelf] = []
    private(set) var error: Error?
    private(set) var loading = false
    private var next: String?
    private var page = 1

    var canLoadMore: Bool { next != nil }

    func loadIfNeeded() async {
        guard shelves.isEmpty, !loading else { return }
        await reload()
    }

    func reload() async {
        loading = true
        defer { loading = false }
        do {
            let home = try await YTMusic.home()
            shelves = home.shelves
            next = home.next
            page = 1
            error = nil
            // The first page is short; the rest of the feed comes behind it.
            await loadMore()
        } catch {
            if shelves.isEmpty, !error.isCancellation { self.error = error }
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
                if model.shelves.isEmpty {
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
