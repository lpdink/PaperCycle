import AppKit
import ImageIO
import UniformTypeIdentifiers

// MARK: - 设置模型

enum IntervalUnit: String, Codable, CaseIterable, Identifiable {
    case seconds, minutes, hours, days
    var id: String { rawValue }
    var label: String {
        switch self {
        case .seconds: return "秒"
        case .minutes: return "分钟"
        case .hours: return "小时"
        case .days: return "天"
        }
    }
    var multiplier: Double {
        switch self {
        case .seconds: return 1
        case .minutes: return 60
        case .hours: return 3600
        case .days: return 86400
        }
    }
}

enum PlayOrder: String, Codable, CaseIterable, Identifiable {
    case shuffle, sequential
    var id: String { rawValue }
    var label: String { self == .shuffle ? "随机" : "顺序" }
}

enum FillMode: String, Codable, CaseIterable, Identifiable {
    case fill, fit, center, stretch
    var id: String { rawValue }
    var label: String {
        switch self {
        case .fill: return "填满裁切"
        case .fit: return "完整留边"
        case .center: return "居中"
        case .stretch: return "拉伸"
        }
    }
}

enum MinResolution: String, Codable, CaseIterable, Identifiable {
    case none, hd, qhd, uhd, screen
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: return "不限制"
        case .hd: return "≥ 1080p"
        case .qhd: return "≥ 2K"
        case .uhd: return "≥ 4K"
        case .screen: return "≥ 屏幕分辨率"
        }
    }
    /// 短边最低像素；nil 表示不过滤
    func minShortSide(screenShortSide: Int) -> Int? {
        switch self {
        case .none: return nil
        case .hd: return 1080
        case .qhd: return 1440
        case .uhd: return 2160
        case .screen: return screenShortSide
        }
    }
}

struct FolderEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    var path: String
    var enabled: Bool = true
    var builtin: Bool? = nil
    var isBuiltin: Bool { builtin == true }
    var displayName: String { (path as NSString).lastPathComponent }
}

struct AppSettings: Codable, Equatable {
    var folders: [FolderEntry] = []
    var intervalValue: Double = 30
    var intervalUnit: IntervalUnit = .minutes
    var order: PlayOrder = .shuffle
    var fillMode: FillMode = .fill
    var fillColorHex: UInt32 = 0x0A0F1E
    var minResolution: MinResolution = .none
    var allScreens: Bool = true
    var startOnLaunch: Bool = true
    var changeOnStart: Bool = true
    var showCountdown: Bool = false
    var pauseWhileMirroring: Bool = true
    var launchAtLogin: Bool = false
    var dailyMode: Bool = false
    var dailyMarket: String = "zh-CN"
    var dailyResolution: String = "uhd"
    var blacklist: [String] = []

    var intervalSeconds: Double { max(5, intervalValue * intervalUnit.multiplier) }

    var intervalLabel: String {
        let v = intervalValue == intervalValue.rounded() ? String(Int(intervalValue)) : String(format: "%.1f", intervalValue)
        return "每 \(v) \(intervalUnit.label)"
    }
}

// MARK: - 扫描器

extension URL {
    /// 目录枚举、Finder 与缓存可能分别给出 /private/var、/var 或符号链接。
    /// 轮换、历史、黑名单和 WebView 均使用同一个文件 URL。
    var libraryURL: URL { resolvingSymlinksInPath().standardizedFileURL }
}

struct ScanResult {
    var urls: [URL] = []
    var counts: [UUID: Int] = [:]
    var missing: [String] = []
    var skippedLowRes: Int = 0
}

enum LibraryScanner {
    static let extensions: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "webp", "tiff", "tif", "bmp", "gif", "avif"]

    static func isImageFile(_ url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }

    static func pixelSize(of url: URL) -> (w: Int, h: Int)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }

    static func scan(entries: [FolderEntry], minShortSide: Int?, blacklist: Set<String>) -> ScanResult {
        var result = ScanResult()
        var seen = Set<String>()
        let fm = FileManager.default
        // 内置源（Bing 缓存）优先认领文件，避免被父级用户文件夹递归重复计入
        let ordered = entries.sorted { ($0.isBuiltin ? 0 : 1) < ($1.isBuiltin ? 0 : 1) }
        let disabledRoots = ordered.filter { $0.isBuiltin && !$0.enabled }.map { URL(fileURLWithPath: $0.path).libraryURL.path + "/" }
        for entry in ordered where entry.enabled {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: entry.path, isDirectory: &isDir) else {
                result.missing.append(entry.path)
                result.counts[entry.id] = 0
                continue
            }
            var found: [URL] = []
            if isDir.boolValue {
                let root = URL(fileURLWithPath: entry.path).libraryURL
                if let en = fm.enumerator(at: root,
                                          includingPropertiesForKeys: [.isRegularFileKey],
                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
                    for case let url as URL in en where isImageFile(url) {
                        if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                            found.append(url)
                        }
                    }
                }
            } else if isImageFile(URL(fileURLWithPath: entry.path)) {
                found.append(URL(fileURLWithPath: entry.path))
            }
            found.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            var kept = 0
            for url in found {
                let file = url.libraryURL
                let std = file.path
                if blacklist.contains(std) || disabledRoots.contains(where: { std.hasPrefix($0) }) || !seen.insert(std).inserted { continue }
                if let minSide = minShortSide, let size = pixelSize(of: url) {
                    if min(size.w, size.h) < minSide {
                        result.skippedLowRes += 1
                        continue
                    }
                }
                result.urls.append(file)
                kept += 1
            }
            result.counts[entry.id] = kept
        }
        return result
    }
}

// MARK: - 纯逻辑（可测试）

enum RotationLogic {
    /// 顺序：下一张索引
    static func sequentialNext(current: Int?, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((current ?? -1) + 1) % count
    }

    /// 洗牌袋：一轮内不重复；抽完重洗，且避免与当前张立即重复
    static func refillBag(count: Int, avoiding current: Int?) -> [Int] {
        var bag = Array(0..<count).shuffled()
        if count > 1, let cur = current, bag.last == cur {
            let j = Int.random(in: 0..<(bag.count - 1))
            bag.swapAt(j, bag.count - 1)
        }
        return bag
    }
}

func formatRemaining(_ t: TimeInterval) -> String {
    let s = max(0, Int(t.rounded()))
    if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) }
    return String(format: "%02d:%02d", s / 60, s % 60)
}

func formatCountdownShort(_ t: TimeInterval) -> String {
    let s = max(0, Int(t.rounded()))
    if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) }
    return String(format: "%d:%02d", s / 60, s % 60)
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
                  green: CGFloat((hex >> 8) & 0xFF) / 255.0,
                  blue: CGFloat(hex & 0xFF) / 255.0,
                  alpha: 1)
    }
}