import Foundation

/// Leaves Indian music out of what Home recommends, when Settings says so.
/// Search, the library and what is opened by hand are not touched.
enum HomeFilter {
    static let key = "hidesIndianMusic"

    static var isOn: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    // MARK: What Home shows

    /// The shelves without it; one about it, or with nothing else, goes.
    static func shelves(_ shelves: [Shelf]) -> [Shelf] {
        guard isOn else { return shelves }
        return shelves.compactMap { shelf in
            guard !isIndian(listTitle: shelf.title) else { return nil }
            var kept = shelf
            kept.items.removeAll(where: isIndian)
            return kept.items.isEmpty ? nil : kept
        }
    }

    static func groups(_ groups: [ChannelGroup]) -> [ChannelGroup] {
        guard isOn else { return groups }
        return groups.compactMap { group in
            var kept = group
            kept.channels.removeAll { isIndian(listTitle: $0.title) }
            return kept.channels.isEmpty ? nil : kept
        }
    }

    static func tracks(_ tracks: [Track]) -> [Track] {
        isOn ? tracks.filter { !isIndian(.track($0)) } : tracks
    }

    /// What a channel plays from. The Indian genre's own, still queued from
    /// before it was hidden, plays on as it is.
    static func playlists(_ playlists: [PlaylistItem], of channel: Channel) -> [PlaylistItem] {
        guard isOn, !isIndian(listTitle: channel.title) else { return playlists }
        return playlists.filter { !isIndian(.playlist($0)) }
    }

    static func tracks(_ list: [Track], of channel: Channel) -> [Track] {
        isIndian(listTitle: channel.title) ? list : tracks(list)
    }

    // MARK: Telling it

    static func isIndian(_ item: MusicItem) -> Bool {
        switch item {
        case .track(let t): isIndian(title: t.title) || isIndian(t.artists)
        case .album(let a): isIndian(title: a.title) || isIndian(a.artists)
        case .artist(let a): ids.contains(a.id) || isIndian(title: a.name)
        // Its line names who is on it, or who made it.
        case .playlist(let p): isIndian(listTitle: p.title) || isIndian([ArtistRef(name: p.subtitle ?? "")])
        }
    }

    /// Half the credits or more: a song with one Indian guest stays.
    private static func isIndian(_ artists: [ArtistRef]) -> Bool {
        var known = 0, all = 0
        for artist in artists {
            if let id = artist.id {
                all += 1
                if ids.contains(id) { known += 1 }
                continue
            }
            // A credit with no page may name several at once.
            for name in split(artist.name) {
                all += 1
                if names.contains(name) { known += 1 }
            }
        }
        return known > 0 && known * 2 >= all
    }

    /// "A、B和C", "A, B & C", without the kind and the plays around it.
    private static func split(_ line: String) -> [String] {
        line.components(separatedBy: " • ")
            .flatMap { $0.replacingOccurrences(of: "和|及| & |, | and ", with: "、", options: .regularExpression).components(separatedBy: "、") }
            .map(plain)
            .filter { !$0.isEmpty && $0.range(of: labels, options: .regularExpression) == nil }
    }

    /// Words of such a line that name nobody.
    private static let labels = "^(播放列表|歌单|播放清單|专辑|專輯|单曲|單曲|迷你专辑|playlist|album|single|ep|youtube music)$|播放|观看|觀看|[0-9] (views|plays)"

    private static func plain(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    // MARK: Words

    /// India's scripts, and words that are used of nothing else.
    private static let sure = "[\\u0900-\\u0DFF]"
        + "|\\b(bollywood|kollywood|tollywood|mollywood|punjabi|tamil|telugu|malayalam|kannada|bhojpuri|haryanvi|marathi|gujarati|carnatic|hindustani|bhangra)\\b"
        + "|宝莱坞|寶萊塢|考莱坞|托莱坞|旁遮普|泰米尔|坦米爾|泰卢固|泰盧固|马拉雅拉姆|卡纳达语|卡纳提克|博杰普尔|印地语|印地語|巴恩格拉"
        + "|ボリウッド|パンジャブ|タミル|テルグ|ヒンディー|발리우드"

    /// Words that say so of a list, though not of a song: "Indian Summer",
    /// and "hindi" is Tagalog for "not".
    private static let ofLists = "\\b(indian?|hindi|desi|i-pop|ghazals?|sandalwood)\\b"
        + "|印度(?!尼西亚|尼西亞)|德西|インド(?!ネシア)|인도(?!네시아)"

    private static func has(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func isIndian(title: String) -> Bool { has(title, sure) }

    static func isIndian(listTitle: String) -> Bool { has(listTitle, sure) || has(listTitle, ofLists) }

    // MARK: Artists

    private static let artists = IndianArtists.list.split(separator: "\n").map { $0.split(separator: "|").map(String.init) }

    private static let ids = Set(artists.compactMap(\.first))

    /// The names that can't well be another's: short single words are left
    /// to their IDs.
    private static let names = Set(artists.flatMap { $0.dropFirst() }.map(plain).filter {
        $0.contains(" ") || $0.count >= 8 || $0.unicodeScalars.contains { $0.value > 0x2E80 }
    })
}
