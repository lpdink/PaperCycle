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
}

enum BingClient {
    static let markets = ["zh-CN", "en-US", "ja-JP", "en-GB", "de-DE", "fr-FR", "en-IN", "pt-BR"]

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
        guard basic.count == 8 else { return nil }
        let y = basic.prefix(4), m = basic.dropFirst(4).prefix(2), d = basic.suffix(2)
        return "\(y)-\(m)-\(d)"
    }

    static func parseArchive(_ data: Data, market: String) -> (urlbase: String, title: String, copyright: String, date: String)? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let images = obj["images"] as? [[String: Any]],
              let first = images.first,
              let urlbase = first["urlbase"] as? String,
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

    static func cacheFile(date: String, market: String, resolution: String) -> URL {
        cacheDir.appendingPathComponent("\(date)-\(market)-\(resolution).jpg")
    }
    static func sidecarFile(date: String, market: String, resolution: String) -> URL {
        cacheDir.appendingPathComponent("\(date)-\(market)-\(resolution).json")
    }

    /// 已缓存的每日壁纸（新→旧）
    static func cachedInfos() -> [DailyInfo] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil) else { return [] }
        var infos: [DailyInfo] = []
        for f in files where f.pathExtension == "json" {
            if let data = try? Data(contentsOf: f),
               let info = try? JSONDecoder().decode(DailyInfo.self, from: data),
               fm.fileExists(atPath: info.path) {
                infos.append(info)
            }
        }
        return infos.sorted { $0.date > $1.date }
    }

    static func fetch(market: String, resolution: String, screenShortSide: Int,
                      completion: @escaping (DailyInfo?, Error?) -> Void) {
        var req = URLRequest(url: archiveURL(market: market), timeoutInterval: 20)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36",
                     forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { data, _, err in
            guard let data, let parsed = parseArchive(data, market: market) else {
                DispatchQueue.main.async { completion(nil, err ?? NSError(domain: "bing", code: -1, userInfo: [NSLocalizedDescriptionKey: "接口响应解析失败"])) }
                return
            }
            let file = cacheFile(date: parsed.date, market: market, resolution: resolution)
            let sidecar = sidecarFile(date: parsed.date, market: market, resolution: resolution)
            let source = imageURL(market: market, urlbase: parsed.urlbase, resolution: resolution, screenShortSide: screenShortSide)
            let info = DailyInfo(date: parsed.date, title: parsed.title, copyright: parsed.copyright,
                                 path: file.path, sourceURL: source.absoluteString, market: market)
            let finish = {
                if let d = try? JSONEncoder().encode(info) { try? d.write(to: sidecar) }
                DispatchQueue.main.async { completion(info, nil) }
            }
            if FileManager.default.fileExists(atPath: file.path) { finish(); return }
            var imgReq = URLRequest(url: source, timeoutInterval: 60)
            imgReq.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36",
                            forHTTPHeaderField: "User-Agent")
            URLSession.shared.dataTask(with: imgReq) { imgData, _, imgErr in
                guard let imgData, imgData.count > 10_000,
                      let src = CGImageSourceCreateWithData(imgData as CFData, nil),
                      CGImageSourceGetCount(src) > 0 else {
                    DispatchQueue.main.async { completion(nil, imgErr ?? NSError(domain: "bing", code: -2, userInfo: [NSLocalizedDescriptionKey: "图片下载失败"])) }
                    return
                }
                do {
                    try imgData.write(to: file, options: .atomic)
                    finish()
                } catch {
                    DispatchQueue.main.async { completion(nil, error) }
                }
            }.resume()
        }.resume()
    }
}