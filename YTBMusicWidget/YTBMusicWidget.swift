import SwiftUI
import UIKit
import WidgetKit

@main
struct YTBMusicWidgets: WidgetBundle {
    var body: some Widget {
        NowPlayingWidget()
    }
}

/// The player on the home screen: what plays, and its controls.
struct NowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetState.widgetKind, provider: NowPlayingProvider()) { entry in
            NowPlayingWidgetView(entry: entry)
        }
        .configurationDisplayName("正在播放")
        .description("不打开 App 就能播放、暂停和切歌。大号的还能看到接下来的歌。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct NowPlayingEntry: TimelineEntry {
    let date: Date
    let state: WidgetState
    /// The covers that have come, by file name.
    var covers: [String: UIImage] = [:]

    init(date: Date, state: WidgetState, covers: [String: UIImage]? = nil) {
        self.date = date
        self.state = state
        self.covers = covers ?? Self.loadCovers(of: state)
    }

    func cover(_ song: WidgetState.Song) -> UIImage? { song.cover.flatMap { covers[$0] } }

    private static func loadCovers(of state: WidgetState) -> [String: UIImage] {
        guard let directory = WidgetState.coversDirectory else { return [:] }
        var covers: [String: UIImage] = [:]
        for name in ([state.song].compactMap { $0 } + state.upcoming).compactMap(\.cover) {
            covers[name] = UIImage(contentsOfFile: directory.appending(path: name).path)
        }
        return covers
    }
}

/// What the app last said. It tells WidgetKit each time that changes, so
/// nothing is asked for between.
struct NowPlayingProvider: TimelineProvider {
    /// In the widget gallery, before anything has played.
    private static let sample = WidgetState(
        song: .init(id: "sample", title: "YTB Music", artist: "正在播放的歌会出现在这里"),
        position: 72, duration: 215, hasNext: true
    )

    func placeholder(in context: Context) -> NowPlayingEntry {
        NowPlayingEntry(date: .now, state: Self.sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (NowPlayingEntry) -> Void) {
        var state = WidgetState.read() ?? WidgetState()
        if context.isPreview, state.song == nil { state = Self.sample }
        completion(NowPlayingEntry(date: .now, state: state))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NowPlayingEntry>) -> Void) {
        let state = WidgetState.read() ?? WidgetState()
        guard let until = state.goodUntil else {
            return completion(Timeline(entries: [NowPlayingEntry(date: .now, state: state)], policy: .never))
        }
        // An app that was killed can't say it stopped: past what it last
        // said, the widget takes it for stopped.
        let stopped = NowPlayingEntry(date: max(until, .now), state: state.paused)
        guard until > .now else { return completion(Timeline(entries: [stopped], policy: .never)) }
        let playing = NowPlayingEntry(date: .now, state: state, covers: stopped.covers)
        completion(Timeline(entries: [playing, stopped], policy: .never))
    }
}
