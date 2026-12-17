import SwiftUI
import WatchKit

/// Albums to play on the phone: the recent, the playing artist's, the
/// saved. Asked for afresh each time the page shows, what was there
/// staying till the answers come; one tapped plays, and the player shows.
struct AlbumsView: View {
    /// Whether the page shows.
    let visible: Bool
    let played: () -> Void

    private enum Load {
        case loading
        case loaded(WatchShelf)
        case failed(String)
    }

    @State private var shelves: [WatchShelf.Kind: Load] = [:]
    /// The album whose playing the phone was asked for.
    @State private var starting: String?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            List {
                ForEach(WatchShelf.Kind.allCases, id: \.self) { kind in
                    section(kind)
                }
            }
            .navigationTitle("专辑")
        }
        .task(id: visible) {
            if visible { await load() }
        }
        .alert("没能播放", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    @ViewBuilder
    private func section(_ kind: WatchShelf.Kind) -> some View {
        switch shelves[kind] ?? .loading {
        case .loading:
            Section(Self.title(kind)) {
                ProgressView().frame(maxWidth: .infinity)
            }
        case .failed(let message):
            Section(Self.title(kind)) {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
        case .loaded(let shelf):
            Section(shelf.title) {
                if let note = shelf.note {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(shelf.albums) { album in
                    Button { play(album) } label: {
                        AlbumRow(album: album, starting: starting == album.id)
                    }
                    .disabled(starting != nil)
                }
            }
        }
    }

    /// Each shelf as its answer comes.
    private func load() async {
        await withTaskGroup(of: (WatchShelf.Kind, Load).self) { group in
            for kind in WatchShelf.Kind.allCases {
                group.addTask {
                    do {
                        guard let shelf = try await PhoneLink.shared.ask(.shelf(kind)).shelf else {
                            return (kind, .failed("iPhone 没有回应"))
                        }
                        return (kind, .loaded(shelf))
                    } catch {
                        return (kind, .failed(error.localizedDescription))
                    }
                }
            }
            for await (kind, load) in group {
                // A shelf shown stays when asking again fails.
                if case .failed = load, case .loaded? = shelves[kind] { continue }
                shelves[kind] = load
            }
        }
    }

    private func play(_ album: WatchAlbum) {
        starting = album.id
        Task {
            do {
                _ = try await PhoneLink.shared.ask(.play(albumID: album.id))
                WKInterfaceDevice.current().play(.click)
                starting = nil
                played()
            } catch {
                starting = nil
                failure = error.localizedDescription
            }
        }
    }

    /// A shelf's heading before the phone names it.
    private static func title(_ kind: WatchShelf.Kind) -> String {
        switch kind {
        case .recent: "最近播放"
        case .artist: "歌手的专辑"
        case .saved: "收藏的专辑"
        }
    }
}

struct AlbumRow: View {
    let album: WatchAlbum
    let starting: Bool

    var body: some View {
        HStack(spacing: 10) {
            AsyncImage(url: album.artwork) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Color.gray.opacity(0.25)
            }
            .frame(width: 38, height: 38)
            .clipShape(.rect(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 1) {
                Text(album.title)
                    .lineLimit(2)
                if !album.subtitle.isEmpty {
                    Text(album.subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if starting {
                ProgressView().frame(width: 20)
            }
        }
    }
}
