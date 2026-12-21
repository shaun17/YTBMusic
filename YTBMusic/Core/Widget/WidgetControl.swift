import UIKit

/// The widget's buttons, done by the player. The app may have been launched
/// for it, in the background, with the queue it was left with.
@MainActor
enum WidgetControl {
    enum Command {
        case setPlaying(Bool)
        case next, previous
        /// To a song coming up, by its ID: the queue may have moved on since
        /// the widget listed it.
        case jump(String)
    }

    static func perform(_ command: Command) async {
        let player = Player.shared
        let wasPlaying = player.isPlaying
        switch command {
        case .setPlaying(true): if !wasPlaying { player.resume() }
        case .setPlaying(false): player.pause()
        case .next: player.next()
        case .previous: player.previous()
        case .jump(let id):
            let i = player.upcoming.firstIndex { $0.id == id } ?? player.queue.firstIndex { $0.id == id }
            if let i { player.jump(to: i) }
        }
        WidgetPublisher.shared.publish()
        // From silence, the app stays awake in the background only as long
        // as this runs, till the song is heard: its audio keeps it so then.
        if !wasPlaying { await heard(player) }
    }

    /// Waits till what was asked to play is heard, or isn't going to be.
    private static func heard(_ player: Player) async {
        let deadline = ContinuousClock.now + .seconds(20)
        while player.isPlaying, player.isBuffering, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(200))
        }
        WidgetPublisher.shared.publish()
    }
}
