import AppIntents

// What the widget's buttons do. The widget only names them: for an
// AudioPlaybackIntent the system runs the app's copy, in the app, which it
// launches in the background when it isn't running.

/// Plays or pauses: which of them is said, so a tap on a widget gone stale
/// does what its button showed.
struct SetPlayingIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "播放或暂停"
    static let isDiscoverable = false

    @Parameter(title: "播放") var play: Bool

    init() {}
    init(play: Bool) { self.play = play }

    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        await WidgetControl.perform(.setPlaying(play))
        #endif
        return .result()
    }
}

struct NextSongIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "下一首"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        await WidgetControl.perform(.next)
        #endif
        return .result()
    }
}

struct PreviousSongIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "上一首"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        await WidgetControl.perform(.previous)
        #endif
        return .result()
    }
}

/// Plays a song the widget lists as coming up.
struct PlayUpcomingIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "播放队列里的歌"
    static let isDiscoverable = false

    @Parameter(title: "歌曲") var songID: String

    init() {}
    init(songID: String) { self.songID = songID }

    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        await WidgetControl.perform(.jump(songID))
        #endif
        return .result()
    }
}
