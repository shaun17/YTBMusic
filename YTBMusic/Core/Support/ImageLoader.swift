import SwiftUI
import UIKit

/// Covers, kept in memory while they are seen and on disk through
/// URLCache, so lists scroll without them blinking in again.
actor ImageLoader {
    static let shared = ImageLoader()

    private let memory = NSCache<NSURL, UIImage>()
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]
    private let session: URLSession

    init() {
        memory.countLimit = 300
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 32 << 20, diskCapacity: 256 << 20)
        config.requestCachePolicy = .returnCacheDataElseLoad
        session = URLSession(configuration: config)
    }

    nonisolated func cached(_ url: URL) -> UIImage? {
        memory.object(forKey: url as NSURL)
    }

    /// A picture's bytes, through the same cache on disk, not kept decoded:
    /// for looking at, not showing.
    nonisolated func data(for url: URL) async -> Data? {
        guard let (data, resp) = try? await session.data(for: Self.request(url)),
              (resp as? HTTPURLResponse)?.statusCode ?? 200 == 200
        else { return nil }
        return data
    }

    func image(for url: URL) async -> UIImage? {
        if let img = memory.object(forKey: url as NSURL) { return img }
        if let task = inFlight[url] { return await task.value }
        let session = session
        let task = Task<UIImage?, Never> {
            var candidates = [url]
            // Not every video has its 720p thumbnail.
            if url.lastPathComponent == "hq720.jpg" {
                candidates.append(url.deletingLastPathComponent().appending(path: "mqdefault.jpg"))
            }
            for u in candidates {
                guard let (data, resp) = try? await session.data(for: Self.request(u)),
                      (resp as? HTTPURLResponse)?.statusCode ?? 200 == 200,
                      let image = UIImage(data: data)
                else { continue }
                let shown = u.host?.hasSuffix("ytimg.com") == true ? Self.trimmingBlackBorders(image) : image
                return await shown.byPreparingForDisplay() ?? shown
            }
            // Offline, or not to be had: the cover kept with a cached song.
            if let kept = CoverStore.image(for: url) {
                let shown = url.host?.hasSuffix("ytimg.com") == true ? Self.trimmingBlackBorders(kept) : kept
                return await shown.byPreparingForDisplay() ?? shown
            }
            return nil
        }
        inFlight[url] = task
        let img = await task.value
        inFlight[url] = nil
        if let img { memory.setObject(img, forKey: url as NSURL) }
        return img
    }

    /// Offline, only what the disk cache has: nothing is asked for.
    nonisolated static func request(_ url: URL) -> URLRequest {
        var req = URLRequest(url: url)
        if AppNetwork.isOfflineNow { req.cachePolicy = .returnCacheDataDontLoad }
        return req
    }

    /// A video's thumbnail without the black its frame came in: old music
    /// videos are 4:3 in 16:9, often letterboxed inside that too, and a
    /// cover cropped from them is mostly bars.
    nonisolated static func trimmingBlackBorders(_ image: UIImage) -> UIImage {
        guard let cg = image.cgImage else { return image }
        let w = 64, h = max(1, Int(64 * Double(cg.height) / Double(cg.width)))
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return image }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        func luma(_ x: Int, _ y: Int) -> Int {
            let i = (y * w + x) * 4
            return (Int(px[i]) * 3 + Int(px[i + 1]) * 6 + Int(px[i + 2])) / 10
        }
        // A row or column is border when nearly all of it is near black.
        func dark(_ values: [Int]) -> Bool { values.filter { $0 > 28 }.count <= values.count / 20 }
        let rowDark = (0..<h).map { y in dark((0..<w).map { luma($0, y) }) }
        let colDark = (0..<w).map { x in dark((0..<h).map { luma(x, $0) }) }
        guard let top = rowDark.firstIndex(of: false), let bottom = rowDark.lastIndex(of: false),
              let left = colDark.firstIndex(of: false), let right = colDark.lastIndex(of: false)
        else { return image }
        let sx = Double(cg.width) / Double(w), sy = Double(cg.height) / Double(h)
        // Stays a little inside the edge, where scaling blurred the bar in.
        let rect = CGRect(x: Double(left + 1) * sx, y: Double(top + 1) * sy,
                          width: Double(right - left - 1) * sx, height: Double(bottom - top - 1) * sy).integral
        guard rect.width > Double(cg.width) * 0.4, rect.height > Double(cg.height) * 0.4,
              rect.width < Double(cg.width) * 0.98 || rect.height < Double(cg.height) * 0.98,
              let cropped = cg.cropping(to: rect)
        else { return image }
        return UIImage(cgImage: cropped, scale: image.scale, orientation: image.imageOrientation)
    }
}

extension NSCache: @retroactive @unchecked Sendable {}

/// A cover at url, filling its frame, with a quiet placeholder until it
/// comes.
struct ArtworkView: View {
    let url: URL?
    var cornerRadius: CGFloat = 6
    var circle = false

    @State private var image: UIImage?

    init(url: URL?, cornerRadius: CGFloat = 6, circle: Bool = false) {
        self.url = url
        self.cornerRadius = cornerRadius
        self.circle = circle
        // Kept in memory: shown from the first frame, not after a blank one.
        _image = State(initialValue: url.flatMap { ImageLoader.shared.cached($0) })
    }

    var body: some View {
        Rectangle()
            .fill(.quaternary)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        // Another picture is another view: the old fades
                        // out as the new fades in.
                        .id(ObjectIdentifier(image))
                        .transition(.opacity)
                } else {
                    Image(systemName: circle ? "person.fill" : "music.note")
                        .font(.title3)
                        .foregroundStyle(.tertiary)
                }
            }
            .clipShape(circle ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)))
            .task(id: url) {
                guard let url else {
                    image = nil
                    return
                }
                if let hit = ImageLoader.shared.cached(url) {
                    if hit !== image { withAnimation(.easeInOut(duration: 0.35)) { image = hit } }
                    return
                }
                // The last picture is another song's or album's: it doesn't
                // stand in for this one while it comes.
                if image != nil { withAnimation(.easeInOut(duration: 0.2)) { image = nil } }
                guard let loaded = await ImageLoader.shared.image(for: url) else { return }
                withAnimation(.easeInOut(duration: image == nil ? 0.2 : 0.35)) { image = loaded }
            }
    }
}
