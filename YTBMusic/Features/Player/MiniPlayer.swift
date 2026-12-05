import SwiftUI

/// The song playing, above the tab bar. Tap for the full player, which
/// grows out of it; swipe sideways for the next or the last song; hold for
/// what can be done with it.
struct MiniPlayer: View {
    /// What the full player zooms out of.
    let zoom: Namespace.ID

    @Environment(Player.self) private var player
    @Environment(Router.self) private var router
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    /// How far a finger has pulled the song sideways.
    @State private var drag: CGFloat = 0
    /// Where the next song comes in from: the side a swipe pushed toward.
    @State private var from: Edge = .trailing
    @State private var swipes = 0

    static let transitionID = "now-playing"

    /// Asked to play, and not making sound yet.
    private var loading: Bool { player.isPlaying && player.isBuffering }

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                ArtworkView(url: player.current?.artwork(120), cornerRadius: 6)
                if loading {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(.black.opacity(0.4))
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                }
            }
            .frame(width: 32, height: 32)
            .animation(.easeInOut(duration: 0.2), value: loading)

            ZStack(alignment: .leading) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(player.current?.title ?? "")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    if placement != .inline, let artist = player.current?.artistLine, !artist.isEmpty {
                        Text(artist)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .id(player.current?.id)
                .transition(.push(from: from))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .offset(x: drag)
            .clipped()
            .animation(.spring(duration: 0.35, bounce: 0.1), value: player.current?.id)

            Button {
                player.toggle()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 36, height: 36)
            }
            .sensoryFeedback(.impact(weight: .light), trigger: player.isPlaying)
            if placement != .inline {
                Button {
                    from = .trailing
                    player.next()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.title3)
                        .frame(width: 36, height: 36)
                }
                .disabled(!player.hasNext)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .contentShape(Rectangle())
        .onTapGesture { router.showsPlayer = true }
        .gesture(swipe)
        .sensoryFeedback(.impact(weight: .medium), trigger: swipes)
        .contextMenu {
            if let t = player.current { TrackMenu(track: t) }
        }
        .matchedTransitionSource(id: Self.transitionID, in: zoom)
    }

    /// Sideways, the song follows the finger a little; let go far enough
    /// and the next (or last) one comes in from that side.
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 16)
            .onChanged { v in
                guard abs(v.translation.width) > abs(v.translation.height) else { return }
                // Resists past the first few points, as an edge does.
                let w = v.translation.width
                drag = w.sign == .minus ? -pow(-w, 0.8) : pow(w, 0.8)
            }
            .onEnded { v in
                let w = v.predictedEndTranslation.width
                if w < -80, player.hasNext {
                    from = .trailing
                    swipes += 1
                    player.next()
                } else if w > 80, player.index > 0 {
                    from = .leading
                    swipes += 1
                    player.jump(to: player.index - 1)
                }
                withAnimation(.spring(duration: 0.35, bounce: 0.2)) { drag = 0 }
            }
    }
}
