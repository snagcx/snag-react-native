#if canImport(UIKit)
import UIKit

/// Loads in-app message images once and keeps them in memory, so a popup can be preloaded when the message
/// arrives and drawn instantly when it's shown. Concurrent requests for the same URL share one download.
@MainActor
final class ImageLoader {
    static let shared = ImageLoader()

    private let cache = NSCache<NSURL, UIImage>()
    private var inflight: [URL: Task<UIImage?, Never>] = [:]
    var session: URLSession = .shared

    init() { cache.countLimit = 30 }

    func cached(_ url: URL) -> UIImage? { cache.object(forKey: url as NSURL) }

    /// Starts loading (if not already) and returns the image, or nil if it couldn't be loaded.
    @discardableResult
    func load(_ url: URL) async -> UIImage? {
        if let img = cached(url) { return img }
        if let t = inflight[url] { return await t.value }
        let session = session
        let t = Task<UIImage?, Never> {
            guard let (data, resp) = try? await session.data(from: url),
                  (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
                  let img = UIImage(data: data) else { return nil }
            return img
        }
        inflight[url] = t
        let img = await t.value
        inflight[url] = nil
        if let img { cache.setObject(img, forKey: url as NSURL) }
        return img
    }

    func prefetch(_ url: URL) { Task { await load(url) } }

    /// Waits for the image, but no longer than `timeout` seconds. The download keeps going in the background.
    func waitFor(_ url: URL, timeout: TimeInterval) async {
        if cached(url) != nil { return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let once = ResumeOnce(c)
            Task { @MainActor in _ = await self.load(url); once.resume() }
            Task { @MainActor in try? await Task.sleep(nanoseconds: UInt64(max(0, timeout) * 1_000_000_000)); once.resume() }
        }
    }
}

/// Resumes a continuation the first time it's asked to, and ignores later calls.
@MainActor
private final class ResumeOnce {
    private var c: CheckedContinuation<Void, Never>?
    init(_ c: CheckedContinuation<Void, Never>) { self.c = c }
    func resume() { c?.resume(); c = nil }
}
#endif
