import AppKit
import ImageIO

/// Bing 每日壁纸：取图方式借鉴 niumoo/bing-wallpaper（HPImageArchive API + urlbase 拼分辨率）
struct DailyInfo: Codable, Equatable {
    var date: String        // yyyy-MM-dd（该图作为"今日壁纸"的日期）
    var title: String
    var copyright: String
    var path: String        // 本地缓存文件
    var sourceURL: String
    var market: String

    var normalized: DailyInfo {
        var info = self
        info.path = URL(fileURLWithPath: path).libraryURL.path
        return info
    }
}

enum BingClient {
    static let markets = ["zh-CN", "en-US", "ja-JP", "en-GB", "de-DE", "fr-FR", "en-IN", "pt-BR"]

    static let resolutions = ["uhd", "1080", "screen"]

    static var cacheDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("PaperCycle/BingDaily", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func host(for market: String) -> String {
        market.lowercased() == "zh-cn" ? "https://cn.bing.com" : "https://www.bing.com"
    }

    static func archiveURL(market: String) -> URL {
        URL(string: "\(host(for: market))/HPImageArchive.aspx?format=js&idx=0&n=1&pid=hp&FORM=BEHPTB&uhd=1&uhdwidth=3840&uhdheight=2160&setmkt=\(market)&setlang=en")!
    }

    /// urlbase + 分辨率后缀；screen 按屏幕短边自适应
    static func imageURL(market: String, urlbase: String, resolution: String, screenShortSide: Int) -> URL {
        let useUHD: Bool
        switch resolution {
        case "1080": useUHD = false
        case "screen": useUHD = screenShortSide >= 2160
        default: useUHD = true
        }
        let suffix = useUHD ? "_UHD.jpg" : "_1920x1080.jpg"
        return URL(string: host(for: market) + urlbase + suffix)!
    }

    static func dateString(fromBasic basic: String) -> String? {
        guard basic.utf8.count == 8, basic.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        let y = basic.prefix(4), m = basic.dropFirst(4).prefix(2), d = basic.suffix(2)
        return "\(y)-\(m)-\(d)"
    }

    static func parseArchive(_ data: Data, market: String) -> (urlbase: String, title: String, copyright: String, date: String)? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let images = obj["images"] as? [[String: Any]],
              let first = images.first,
              let urlbase = first["urlbase"] as? String, urlbase.hasPrefix("/"),
              URL(string: host(for: market) + urlbase + "_UHD.jpg") != nil,
              let enddate = first["enddate"] as? String,
              let date = dateString(fromBasic: enddate) else { return nil }
        return (urlbase,
                first["title"] as? String ?? "",
                first["copyright"] as? String ?? "",
                date)
    }

    static func nextMidnight(after date: Date = Date()) -> Date {
        let cal = Calendar.current
        let start = cal.startOfDay(for: date)
        return cal.date(byAdding: .day, value: 1, to: start) ?? date.addingTimeInterval(86400)
    }

    /// 每个路径只保留一条，同日优先最近写入的元数据。
    static func cachedInfos(in directory: URL) -> [DailyInfo] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        var infos: [(DailyInfo, Date)] = []
        for f in files where f.pathExtension == "json" {
            if let data = try? Data(contentsOf: f),
               let info = try? JSONDecoder().decode(DailyInfo.self, from: data),
               (try? URL(fileURLWithPath: info.path).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                let modified = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                infos.append((info.normalized, modified ?? .distantPast))
            }
        }
        infos.sort {
            if $0.0.date != $1.0.date { return $0.0.date > $1.0.date }
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            return $0.0.path < $1.0.path
        }
        var seen = Set<String>()
        return infos.compactMap { seen.insert($0.0.path).inserted ? $0.0 : nil }
    }

    // URLSession 回调可能交错。下载前查一次，提交时在锁内重新确认版本及文件名。
    private static let cacheLock = NSLock()

    /// 首张沿用原路径，来源变化时追加序号。即使早期版本被移除，仍按完整来源 URL 复用已有版本。
    static func cachedOrStore(_ requested: DailyInfo, jpeg: Data? = nil) throws -> DailyInfo? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let fm = FileManager.default
        let target = URL(fileURLWithPath: requested.path, isDirectory: false)
        let directory = target.deletingLastPathComponent().libraryURL
        let base = directory.appendingPathComponent(target.lastPathComponent, isDirectory: false)
        let stem = base.deletingPathExtension().lastPathComponent
        let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        var info = requested
        for file in files where file.pathExtension == "jpg" {
            let name = file.deletingPathExtension().lastPathComponent
            guard name == stem || name.hasPrefix(stem + "-") else { continue }
            let sidecar = file.deletingPathExtension().appendingPathExtension("json")
            guard let data = try? Data(contentsOf: sidecar),
                  let old = try? JSONDecoder().decode(DailyInfo.self, from: data),
                  old.normalized.path == file.libraryURL.path, old.sourceURL == requested.sourceURL,
                  LibraryScanner.pixelSize(of: file) != nil else { continue }
            info.path = file.libraryURL.path
            try JSONEncoder().encode(info).write(to: sidecar, options: .atomic)
            return info
        }
        guard let jpeg else { return nil }
        var file = base
        var sidecar = base.deletingPathExtension().appendingPathExtension("json")
        var version = 1
        // 保留已有文件（包括缺任一配对的旧版本），目录冲突明确报错。
        var isDirectory: ObjCBool = false
        while fm.fileExists(atPath: file.path, isDirectory: &isDirectory)
            || fm.fileExists(atPath: sidecar.path, isDirectory: &isDirectory) {
            if isDirectory.boolValue { throw CocoaError(.fileWriteFileExists) }
            version += 1
            file = directory.appendingPathComponent("\(stem)-\(version).jpg", isDirectory: false)
            sidecar = file.deletingPathExtension().appendingPathExtension("json")
        }
        info.path = file.path
        // 扫描器可见 JPEG 才算提交。元数据失败不会留下孤图，旧版本从不覆盖。
        try JSONEncoder().encode(info).write(to: sidecar, options: .atomic)
        do {
            try jpeg.write(to: file, options: .atomic)
        } catch {
            try? fm.removeItem(at: sidecar)
            throw error
        }
        return info
    }

    static func fetch(market: String, resolution: String, screenShortSide: Int,
                      directory: URL = cacheDir, completion: @escaping (DailyInfo?, Error?) -> Void) {
        guard markets.contains(market), resolutions.contains(resolution) else {
            completion(nil, URLError(.badURL))
            return
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            completion(nil, error)
            return
        }
        var req = URLRequest(url: archiveURL(market: market), timeoutInterval: 20)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36",
                     forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { data, response, err in
            guard err == nil, (response as? HTTPURLResponse)?.statusCode == 200,
                  let data, let parsed = parseArchive(data, market: market) else {
                DispatchQueue.main.async { completion(nil, err ?? NSError(domain: "bing", code: -1, userInfo: [NSLocalizedDescriptionKey: "接口响应解析失败"])) }
                return
            }
            let stem = "\(parsed.date)-\(market)-\(resolution)"
            let file = directory.appendingPathComponent(stem + ".jpg")
            let source = imageURL(market: market, urlbase: parsed.urlbase, resolution: resolution, screenShortSide: screenShortSide)
            let info = DailyInfo(date: parsed.date, title: parsed.title, copyright: parsed.copyright,
                                 path: file.path, sourceURL: source.absoluteString, market: market)
            do {
                if let hit = try cachedOrStore(info) {
                    DispatchQueue.main.async { completion(hit, nil) }
                    return
                }
            } catch {
                DispatchQueue.main.async { completion(nil, error) }
                return
            }
            var imgReq = URLRequest(url: source, timeoutInterval: 60)
            imgReq.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36",
                            forHTTPHeaderField: "User-Agent")
            URLSession.shared.dataTask(with: imgReq) { imgData, imgResponse, imgErr in
                guard imgErr == nil, (imgResponse as? HTTPURLResponse)?.statusCode == 200,
                      let imgData, imgData.count > 10_000,
                      let src = CGImageSourceCreateWithData(imgData as CFData, nil),
                      CGImageSourceGetCount(src) > 0 else {
                    DispatchQueue.main.async { completion(nil, imgErr ?? NSError(domain: "bing", code: -2, userInfo: [NSLocalizedDescriptionKey: "图片下载失败"])) }
                    return
                }
                do {
                    let stored = try cachedOrStore(info, jpeg: imgData)
                    DispatchQueue.main.async { completion(stored, nil) }
                } catch {
                    DispatchQueue.main.async { completion(nil, error) }
                }
            }.resume()
        }.resume()
    }
}