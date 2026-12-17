import Foundation

/// Where what plays offline is kept: songs, their covers and lyrics. In
/// Application Support, which iOS leaves alone when space runs low (Caches
/// it clears), and out of the device's backups, as all of it can be had
/// again.
enum OfflineStore {
    /// A folder of it, made if need be, kept out of backups.
    static func directory(_ name: String) -> URL {
        var dir = URL.applicationSupportDirectory.appending(path: name, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir
    }

    /// Moves a folder kept elsewhere before into Application Support: in
    /// one rename when it isn't there yet, else file by file, what is there
    /// already staying.
    static func move(_ old: URL, into name: String) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: old.path) else { return }
        let new = URL.applicationSupportDirectory.appending(path: name, directoryHint: .isDirectory)
        try? fm.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: new.path), (try? fm.moveItem(at: old, to: new)) != nil { return }
        try? fm.createDirectory(at: new, withIntermediateDirectories: true)
        for file in (try? fm.contentsOfDirectory(at: old, includingPropertiesForKeys: nil)) ?? [] {
            let to = new.appending(path: file.lastPathComponent)
            if !fm.fileExists(atPath: to.path) { try? fm.moveItem(at: file, to: to) }
        }
        try? fm.removeItem(at: old)
    }

    /// Bytes a folder's files take on disk.
    static func usage(of dir: URL) -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0) }
    }

    /// Empties a folder.
    static func empty(_ dir: URL) {
        for file in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
