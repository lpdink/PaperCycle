import AppKit
import ImageIO

/// 缩略图缓存：CGImageSource 解码，后台生成；供 WebView 自定义 scheme 与离屏渲染使用
final class ThumbCache {
    static let shared = ThumbCache()
    private var imageCache: [String: NSImage] = [:]
    private var dataCache: [String: Data] = [:]
    private let lock = NSLock()

    private func key(_ url: URL, _ maxPixel: Int) -> String { "\(url.path)|\(maxPixel)" }

    func cached(_ url: URL, _ maxPixel: Int) -> NSImage? {
        lock.lock(); defer { lock.unlock() }
        return imageCache[key(url, maxPixel)]
    }

    private func store(_ image: NSImage, _ url: URL, _ maxPixel: Int) {
        lock.lock()
        if imageCache.count > 1200 { imageCache.removeAll() }
        imageCache[key(url, maxPixel)] = image
        lock.unlock()
    }

    private func decode(_ url: URL, _ maxPixel: Int) -> NSImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// 同步解码并写入缓存（仅测试/离屏渲染调用）
    @discardableResult
    func preloadSync(_ url: URL, _ maxPixel: Int) -> NSImage? {
        if let img = cached(url, maxPixel) { return img }
        guard let img = decode(url, maxPixel) else { return nil }
        store(img, url, maxPixel)
        return img
    }

    func load(_ url: URL, _ maxPixel: Int, completion: @escaping (NSImage?) -> Void) {
        if let img = cached(url, maxPixel) { completion(img); return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let img = self.decode(url, maxPixel)
            if let img { self.store(img, url, maxPixel) }
            DispatchQueue.main.async { completion(img) }
        }
    }

    /// PNG 数据（WebView pcimg:// scheme 用）
    func pngData(_ url: URL, _ maxPixel: Int, completion: @escaping (Data?) -> Void) {
        let k = key(url, maxPixel)
        lock.lock()
        if let d = dataCache[k] { lock.unlock(); completion(d); return }
        lock.unlock()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            var data: Data?
            if let img = self.cached(url, maxPixel) ?? self.decode(url, maxPixel),
               let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                let rep = NSBitmapImageRep(cgImage: cg)
                data = rep.representation(using: .png, properties: [:])
            }
            if let data {
                self.lock.lock()
                if self.dataCache.count > 1200 { self.dataCache.removeAll() }
                self.dataCache[k] = data
                self.lock.unlock()
            }
            DispatchQueue.main.async { completion(data) }
        }
    }

    /// 同步预载 PNG 数据（离屏渲染用）
    func preloadDataSync(_ url: URL, _ maxPixel: Int) {
        let k = key(url, maxPixel)
        lock.lock()
        let has = dataCache[k] != nil
        lock.unlock()
        if has { return }
        if let img = preloadSync(url, maxPixel),
           let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let rep = NSBitmapImageRep(cgImage: cg)
            if let data = rep.representation(using: .png, properties: [:]) {
                lock.lock(); dataCache[k] = data; lock.unlock()
            }
        }
    }
}