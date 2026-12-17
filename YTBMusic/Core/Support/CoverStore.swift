import CryptoKit
import Foundation
import UIKit

/// A cover for each song cached, kept beside the audio: so the players and
/// the lists show it offline, at whatever size they ask. One copy at 600
/// px, the size the lock screen fetches anyway, by `Artwork.key`.
enum CoverStore {
    static let directory: URL = OfflineStore.directory("covers")
    static let size = 600

    static func fileURL(for url: URL) -> URL {
        let digest = Insecure.SHA1.hash(data: Data(Artwork.key(for: url).utf8))
        return directory.appending(path: digest.map { String(format: "%02x", $0) }.joined() + ".jpg")
    }

    /// The cover kept for url's picture, at any size.
    static func image(for url: URL) -> UIImage? {
        guard let data = try? Data(contentsOf: fileURL(for: url)) else { return nil }
        return UIImage(data: data)
    }

    /// Keeps the covers of tracks not kept yet, one after another: from the
    /// image cache when it has them, else fetched (online only).
    static func save(_ tracks: [Track]) async {
        for track in tracks {
            guard let url = track.artwork(size) else { continue }
            let file = fileURL(for: url)
            guard !FileManager.default.fileExists(atPath: file.path),
                  let data = await ImageLoader.shared.data(for: url), UIImage(data: data) != nil
            else { continue }
            try? data.write(to: file, options: .atomic)
        }
    }

    /// Lets go of the covers no song cached shows; not those kept within
    /// the hour, for songs described meanwhile.
    static func sweep(keeping tracks: [Track]) {
        let keep = Set(tracks.compactMap { $0.artwork(size) }.map { fileURL(for: $0).lastPathComponent })
        let since = Date.now.addingTimeInterval(-3600)
        for file in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where !keep.contains(file.lastPathComponent) {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modified < since { try? FileManager.default.removeItem(at: file) }
        }
    }

    static func clear() { OfflineStore.empty(directory) }
}
