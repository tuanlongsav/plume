import AppKit
import ImageIO

/// Decoded avatars, keyed by URL. Bounded by entry count and memory budget
/// (LRU), deduplicates in-flight fetches, and downsamples off the main thread.
/// Cache state is main-thread only.
public enum AvatarCache {
    private struct Entry {
        let image: NSImage
        let bytes: Int
    }

    public static let defaultMaxPixelSize = 192
    static let defaultLimit = 96
    static let defaultMaxBytes = 16 * 1024 * 1024

    static var limit = defaultLimit
    static var maxBytes = defaultMaxBytes

    private static var entries: [URL: Entry] = [:]
    /// Oldest (least recently used) first, newest last.
    private static var order: [URL] = []
    private static var totalBytes = 0
    private static var inFlight: [URL: [(NSImage) -> Void]] = [:]

    /// Dedicated ephemeral session: no on-disk URLCache bloat and bounded timeouts.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }()

    static var count: Int { entries.count }
    static var cachedBytes: Int { totalBytes }

    public static func image(for url: URL) -> NSImage? {
        guard let entry = entries[url] else { return nil }
        touch(url)
        return entry.image
    }

    public static func store(_ image: NSImage, for url: URL) {
        let bytes = estimatedBytes(for: image)
        if let existing = entries[url] {
            totalBytes = max(0, totalBytes - existing.bytes)
            entries[url] = Entry(image: image, bytes: bytes)
            totalBytes += bytes
            touch(url)
        } else {
            entries[url] = Entry(image: image, bytes: bytes)
            order.append(url)
            totalBytes += bytes
        }
        evictIfNeeded()
    }

    public static func clear() {
        entries.removeAll()
        order.removeAll()
        totalBytes = 0
    }

    static func resetForTesting() {
        clear()
        inFlight.removeAll()
        limit = defaultLimit
        maxBytes = defaultMaxBytes
    }

    /// Decode and downsample image data to at most `maxPixelSize` pixels on its
    /// longest edge using ImageIO, falling back to `NSImage(data:)` for formats
    /// ImageIO cannot thumbnail. Safe to call off the main thread.
    public static func downsample(data: Data, maxPixelSize: Int = defaultMaxPixelSize) -> NSImage? {
        guard !data.isEmpty else { return nil }
        let pixelLimit = max(1, maxPixelSize)
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
        ]
        if let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) {
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: pixelLimit,
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
                let rep = NSBitmapImageRep(cgImage: cgImage)
                let image = NSImage(size: NSSize(width: cgImage.width, height: cgImage.height))
                image.addRepresentation(rep)
                return image
            }
        }
        return NSImage(data: data)
    }

    /// Fetch once per URL (coalescing concurrent callers), decode off the main
    /// thread, then serve from memory. `done` always runs on the main thread.
    public static func load(_ url: URL, done: @escaping (NSImage) -> Void) {
        load(url, maxPixelSize: defaultMaxPixelSize, fetch: { completion in
            fetchData(from: url, completion: completion)
        }, done: done)
    }

    /// Testable entry point sharing the exact cache + in-flight deduplication path.
    static func load(_ url: URL,
                     maxPixelSize: Int = defaultMaxPixelSize,
                     fetch: (@escaping (Data?) -> Void) -> Void,
                     done: @escaping (NSImage) -> Void) {
        if let cached = image(for: url) {
            done(cached)
            return
        }
        if inFlight[url] != nil {
            inFlight[url]?.append(done)
            return
        }
        inFlight[url] = [done]
        fetch { data in
            let decoded = data.flatMap { downsample(data: $0, maxPixelSize: maxPixelSize) }
            DispatchQueue.main.async {
                let callbacks = inFlight.removeValue(forKey: url) ?? []
                guard let decoded else { return }
                store(decoded, for: url)
                for callback in callbacks {
                    callback(decoded)
                }
            }
        }
    }

    private static func fetchData(from url: URL, completion: @escaping (Data?) -> Void) {
        session.dataTask(with: url) { data, response, error in
            guard error == nil, let data else {
                completion(nil)
                return
            }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                completion(nil)
                return
            }
            completion(data)
        }.resume()
    }

    private static func touch(_ url: URL) {
        guard order.last != url else { return }
        if let index = order.firstIndex(of: url) {
            order.remove(at: index)
        }
        order.append(url)
    }

    private static func evictIfNeeded() {
        while !order.isEmpty && (order.count > limit || totalBytes > maxBytes) {
            let oldest = order.removeFirst()
            if let removed = entries.removeValue(forKey: oldest) {
                totalBytes = max(0, totalBytes - removed.bytes)
            }
        }
    }

    static func estimatedBytes(for image: NSImage) -> Int {
        var maxRepBytes = 0
        for rep in image.representations where rep.pixelsWide > 0 && rep.pixelsHigh > 0 {
            let bits = (rep as? NSBitmapImageRep)?.bitsPerPixel ?? 0
            let bpp = bits > 0 ? max(1, (bits + 7) / 8) : 4
            let repBytes = rep.pixelsWide * rep.pixelsHigh * bpp
            if repBytes > maxRepBytes { maxRepBytes = repBytes }
        }
        if maxRepBytes > 0 { return maxRepBytes }
        let w = max(1, Int(ceil(image.size.width)))
        let h = max(1, Int(ceil(image.size.height)))
        return w * h * 4
    }
}
