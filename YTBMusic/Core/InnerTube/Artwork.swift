import Foundation

/// Asks the image CDNs for a picture near the size it will show at:
/// googleusercontent resizes on request, ytimg has a few fixed sizes.
enum Artwork {
    static func url(_ pic: String?, size: Int) -> URL? {
        guard var pic, !pic.isEmpty else { return nil }
        if pic.hasPrefix("//") { pic = "https:" + pic }
        guard let comps = URLComponents(string: pic), let host = comps.host else { return URL(string: pic) }
        if host.hasSuffix("googleusercontent.com") || host.hasSuffix("ggpht.com") {
            return URL(string: resize(pic, width: size, height: size))
        }
        if host.hasSuffix("ytimg.com") {
            let parts = comps.path.split(separator: "/", omittingEmptySubsequences: false)
            if parts.count >= 4, parts[1] == "vi" || parts[1] == "vi_webp", !parts[2].isEmpty {
                // The 4:3 sizes come letterboxed; mqdefault and hq720 are
                // the video's own 16:9, which crops cleanly to a square.
                let name = size <= 320 ? "mqdefault.jpg" : "hq720.jpg"
                return URL(string: "https://i.ytimg.com/vi/\(parts[2])/\(name)")
            }
        }
        return URL(string: pic)
    }

    /// A googleusercontent picture at width×height: cropped to fill if it
    /// was cropped already, else fit inside.
    static func resize(_ pic: String, width: Int, height: Int) -> String {
        var base = pic
        var opts = ""
        if let eq = pic.lastIndex(of: "="), let slash = pic.lastIndex(of: "/"), eq > slash {
            base = String(pic[..<eq])
            opts = String(pic[pic.index(after: eq)...])
        }
        let crop = opts.split(separator: "-").contains("p")
        return base + "=w\(width)-h\(height)" + (crop ? "-p" : "") + "-l90-rj"
    }
}
