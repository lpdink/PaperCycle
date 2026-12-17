import AppKit
import Combine
import CoreGraphics
import ServiceManagement

/// 应用唯一状态源：设置、图库、轮换引擎、历史。
final class Store: ObservableObject {
    @Published var settings: AppSettings {
        didSet { settingsChanged(from: oldValue) }
    }
    @Published private(set) var images: [URL] = []
    @Published private(set) var currentURL: URL?
    @Published private(set) var isRunning = false
    @Published private(set) var nextChange: Date?
    @Published private(set) var pausedRemaining: TimeInterval?
    @Published private(set) var now = Date()
    @Published private(set) var isScanning = false
    @Published private(set) var folderCounts: [UUID: Int] = [:]
    @Published private(set) var history: [URL] = []          // 最新在前
    @Published private(set) var changesToday = 0
    @Published private(set) var dailyInfo: DailyInfo?
    @Published private(set) var dailyFetching = false
    @Published private(set) var dailyError: String?
    @Published private(set) var nextDailyChange: Date?
    @Published var lastError: String?

    var tickHandler: (() -> Void)?
    var changeHandler: (() -> Void)?
    struct WallpaperDisplay {
        let imageURL: () -> URL?
        let setImage: (URL, [NSWorkspace.DesktopImageOptionKey: Any]) -> Bool
    }

    /// 按系统主显示器在前的顺序枚举当前屏幕，测试可模拟热插拔和异步写入。
    var wallpaperDisplays: () -> [WallpaperDisplay] = {
        let workspace = NSWorkspace.shared
        return NSScreen.screens.map { screen in
            WallpaperDisplay(imageURL: { workspace.desktopImageURL(for: screen) }, setImage: { url, options in
                do {
                    try workspace.setDesktopImageURL(url, for: screen, options: options)
                    return true
                } catch {
                    return false
                }
            })
        }
    }
    /// 测试注入：拦截 Bing 取图
    var dailyProvider: ((String, String, Int, @escaping (DailyInfo?, Error?) -> Void) -> Void)?
    private var rotationSnapshot: (running: Bool, remaining: TimeInterval?)?
    /// 每日图缓存目录（测试可注入）；作为内置图库源自动入库
    var dailyCacheDir: URL = BingClient.cacheDir

    let prefix: String
    private var bag: [Int] = []
    private var scanGeneration = UUID()
    private var suppressSettingsHook = false
    private var timer: Timer?
    private var wallpaperSyncWork: DispatchWorkItem?
    private var pendingDailyWallpaper: URL?
    private var todayKey: String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    init(prefix: String = "papercycle", autostart: Bool = true) {
        self.prefix = prefix
        if let data = UserDefaults.standard.data(forKey: "\(prefix).settings.v1"),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            self.settings = decoded
        } else {
            self.settings = AppSettings()
        }
        if let path = UserDefaults.standard.string(forKey: "\(prefix).current.v1"),
           FileManager.default.fileExists(atPath: path) {
            self.currentURL = URL(fileURLWithPath: path)
        }
        if let data = UserDefaults.standard.data(forKey: "\(prefix).history.v1"),
           let paths = try? JSONDecoder().decode([String].self, from: data) {
            self.history = paths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        }
        if UserDefaults.standard.string(forKey: "\(prefix).today.date") == todayKey {
            self.changesToday = UserDefaults.standard.integer(forKey: "\(prefix).today.count")
        }
        syncLoginItemStatus()
        dailyInfo = BingClient.cachedInfos().first
        if !BingClient.cachedInfos().isEmpty { ensureBuiltinFolder() }
        rescan()
        if settings.dailyMode {
            rotationSnapshot = (settings.startOnLaunch, nil)
            refreshDaily(apply: true)
        }
        if autostart && settings.startOnLaunch && !settings.folders.isEmpty {
            start()
        }
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(screensChanged), name: NSWorkspace.screensDidWakeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    deinit { timer?.invalidate() }

    // MARK: 设置变更

    private func settingsChanged(from old: AppSettings) {
        if suppressSettingsHook { return }
        persistSettings()
        if old.folders != settings.folders || old.minResolution != settings.minResolution || old.blacklist != settings.blacklist {
            if old.blacklist != settings.blacklist {
                let bl = Set(settings.blacklist)
                images.removeAll { bl.contains($0.standardizedFileURL.path) }
                if let cur = currentURL, bl.contains(cur.standardizedFileURL.path) { currentURL = nil }
                bag = []
            }
            rescan()
        }
        if old.intervalSeconds != settings.intervalSeconds {
            if isRunning {
                nextChange = Date().addingTimeInterval(settings.intervalSeconds)
            } else if let pr = pausedRemaining {
                pausedRemaining = min(pr, settings.intervalSeconds)
            }
        }
        if old.order != settings.order { bag = [] }
        if settings.dailyMode && (old.dailyMarket != settings.dailyMarket || old.dailyResolution != settings.dailyResolution) {
            refreshDaily(apply: true)
        }
        if old.fillMode != settings.fillMode || old.fillColorHex != settings.fillColorHex || old.allScreens != settings.allScreens {
            if let cur = currentURL { _ = applyWallpaper(cur) }
        }
        tickHandler?()
    }

    private func persistSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: "\(prefix).settings.v1")
        }
    }

    private func mutateSettings(_ block: (inout AppSettings) -> Void) {
        suppressSettingsHook = true
        block(&settings)
        suppressSettingsHook = false
        persistSettings()
    }

    // MARK: 扫描

    private func screenShortSide() -> Int {
        guard let s = NSScreen.main else { return 1080 }
        return Int(min(s.frame.width, s.frame.height) * s.backingScaleFactor)
    }

    func rescan(completion: (() -> Void)? = nil) {
        let gen = UUID()
        scanGeneration = gen
        let entries = settings.folders
        let minSide = settings.minResolution.minShortSide(screenShortSide: screenShortSide())
        let bl = Set(settings.blacklist)
        isScanning = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = LibraryScanner.scan(entries: entries, minShortSide: minSide, blacklist: bl)
            DispatchQueue.main.async {
                guard let self, self.scanGeneration == gen else { return }
                self.applyScanResult(result)
                self.isScanning = false
                completion?()
            }
        }
    }

    /// 同步扫描（测试 / 预览渲染用）
    func rescanSync() {
        let result = LibraryScanner.scan(entries: settings.folders,
                                         minShortSide: settings.minResolution.minShortSide(screenShortSide: screenShortSide()),
                                         blacklist: Set(settings.blacklist))
        applyScanResult(result)
    }

    private func applyScanResult(_ result: ScanResult) {
        images = result.urls
        folderCounts = result.counts
        if let cur = currentURL, !images.contains(cur) {
            // 当前图仍在磁盘但被过滤/拉黑时保留预览，仅从轮换池移除
            if !FileManager.default.fileExists(atPath: cur.path) { currentURL = nil }
        }
        bag = []
        if !result.missing.isEmpty {
            lastError = "文件夹不存在：\(result.missing.map { ($0 as NSString).lastPathComponent }.joined(separator: "、"))"
        } else if result.skippedLowRes > 0 {
            lastError = nil
        }
    }

    // MARK: 运行控制

    func start() {
        guard !isRunning else { return }
        isRunning = true
        pausedRemaining = nil
        lastError = nil
        if images.isEmpty {
            rescan { [weak self] in
                guard let self, self.isRunning else { return }
                if self.images.isEmpty {
                    self.lastError = "图库为空：请先添加图片文件夹"
                    self.pause()
                } else {
                    self.bootstrap()
                }
            }
        } else {
            bootstrap()
        }
        tickHandler?()
    }

    private func bootstrap() {
        if settings.changeOnStart {
            advance(manual: false)
        } else {
            nextChange = Date().addingTimeInterval(settings.intervalSeconds)
        }
    }

    /// 暂停：冻结剩余时间，不清零、不换图
    func pause() {
        guard isRunning else { return }
        pausedRemaining = max(0, nextChange?.timeIntervalSince(now) ?? 0)
        isRunning = false
        nextChange = nil
        tickHandler?()
    }

    /// 继续：从冻结的剩余时间接着倒计时，不立即换图
    func resume() {
        guard !isRunning else { return }
        isRunning = true
        nextChange = Date().addingTimeInterval(pausedRemaining ?? settings.intervalSeconds)
        pausedRemaining = nil
        tickHandler?()
    }

    func toggleRunning() {
        if isRunning { pause() }
        else if pausedRemaining != nil { resume() }
        else { start() }
    }

    /// 测试钩子：自测不跑 runloop 时手动同步时钟
    func syncNow() { now = Date() }

    private func tick() {
        now = Date()
        if settings.dailyMode {
            if !dailyFetching && (nextDailyChange == nil || now >= nextDailyChange!) {
                refreshDaily(apply: true)
            }
            tickHandler?()
            return
        }
        if isRunning, let next = nextChange, now >= next {
            if settings.pauseWhileMirroring && CGDisplayIsInMirrorSet(CGMainDisplayID()) != 0 {
                nextChange = now.addingTimeInterval(20)   // 投屏/镜像中：稍后再试
            } else {
                advance(manual: false)
            }
        }
        tickHandler?()
    }

    @objc private func didWake() {
        now = Date()
        if settings.dailyMode {
            if !dailyFetching && (nextDailyChange == nil || now >= nextDailyChange!) {
                refreshDaily(apply: true)
            }
        } else if isRunning, let next = nextChange, now >= next {
            advance(manual: false)
        }
        screensChanged()
        tickHandler?()
    }

    @objc private func screensChanged() {
        if currentURL != nil || pendingDailyWallpaper != nil { scheduleWallpaperSync() }
    }

    private func scheduleWallpaperSync(after delay: TimeInterval = 0.5, passes: Int = 4) {
        wallpaperSyncWork?.cancel()
        // 唤醒或热插拔后，显示器列表与各屏桌面可能分步就绪。
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.wallpaperSyncWork = nil
            self.syncWallpaper()
            if passes > 1 {
                self.scheduleWallpaperSync(after: delay * 2, passes: passes - 1)
            }
        }
        wallpaperSyncWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func syncWallpaper() {
        guard let url = pendingDailyWallpaper ?? currentURL,
              FileManager.default.fileExists(atPath: url.path),
              writeWallpaper(url, onlyIfDifferent: true) else { return }
        if pendingDailyWallpaper != nil {
            recordCurrent(url)
            tickHandler?()
        }
    }

    // MARK: 轮换

    func advance(manual: Bool) {
        let fm = FileManager.default
        let valid = images.filter { fm.fileExists(atPath: $0.path) }
        if valid.count != images.count { images = valid; bag = [] }
        guard !images.isEmpty else {
            lastError = "没有可用的图片，请先添加文件夹并扫描"
            if !manual { pause() }
            return
        }
        let currentIdx = currentURL.flatMap { images.firstIndex(of: $0) }
        let idx: Int
        switch settings.order {
        case .sequential:
            idx = RotationLogic.sequentialNext(current: currentIdx, count: images.count)
        case .shuffle:
            if bag.isEmpty { bag = RotationLogic.refillBag(count: images.count, avoiding: currentIdx) }
            idx = bag.removeLast()
        }
        setWallpaper(to: images[idx])
    }

    /// 应用指定图片（图库点击 / 历史回退 / 轮换）
    func setWallpaper(to url: URL) {
        guard applyWallpaper(url) else {
            lastError = "设置壁纸失败：\(url.lastPathComponent)"
            return
        }
        lastError = nil
        recordCurrent(url)
        if isRunning {
            nextChange = Date().addingTimeInterval(settings.intervalSeconds)
        } else if !settings.dailyMode {
            pausedRemaining = settings.intervalSeconds   // 暂停中手动换图：下一张重新计满间隔
        }
        tickHandler?()
    }

    /// 记录当前壁纸 / 历史 / 统计（轮换与每日模式共用）
    private func recordCurrent(_ url: URL) {
        if pendingDailyWallpaper != nil { dailyError = nil }
        pendingDailyWallpaper = nil
        currentURL = url
        history.removeAll { $0 == url }
        history.insert(url, at: 0)
        if history.count > 24 { history.removeLast(history.count - 24) }
        UserDefaults.standard.set(url.path, forKey: "\(prefix).current.v1")
        if let data = try? JSONEncoder().encode(history.map { $0.path }) {
            UserDefaults.standard.set(data, forKey: "\(prefix).history.v1")
        }
        bumpTodayCount()
        changeHandler?()
    }

    private func bumpTodayCount() {
        if UserDefaults.standard.string(forKey: "\(prefix).today.date") != todayKey {
            UserDefaults.standard.set(todayKey, forKey: "\(prefix).today.date")
            changesToday = 0
        }
        changesToday += 1
        UserDefaults.standard.set(changesToday, forKey: "\(prefix).today.count")
    }

    func previous() {
        guard let cur = currentURL,
              let i = history.firstIndex(of: cur), i + 1 < history.count else { return }
        setWallpaper(to: history[i + 1])
    }

    var canGoPrevious: Bool {
        guard let cur = currentURL, let i = history.firstIndex(of: cur) else { return false }
        return i + 1 < history.count
    }

    func blacklistCurrent() {
        guard let cur = currentURL else { return }
        mutateBlacklistAdd(cur.standardizedFileURL.path)
        if currentURL == nil { advance(manual: true) }
    }

    func mutateBlacklistAdd(_ path: String) {
        guard !settings.blacklist.contains(path) else { return }
        mutateSettings { $0.blacklist.append(path) }
        let bl = Set(settings.blacklist)
        images.removeAll { bl.contains($0.standardizedFileURL.path) }
        if let cur = currentURL, bl.contains(cur.standardizedFileURL.path) { currentURL = nil }
        bag = []
    }

    func removeFromBlacklist(_ path: String) {
        mutateSettings { $0.blacklist.removeAll { $0 == path } }
        rescan()
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: 壁纸应用

    @discardableResult
    private func applyWallpaper(_ url: URL) -> Bool {
        let applied = writeWallpaper(url, onlyIfDifferent: false)
        if applied && settings.allScreens { scheduleWallpaperSync() }
        return applied
    }

    private func writeWallpaper(_ url: URL, onlyIfDifferent: Bool) -> Bool {
        let displays = wallpaperDisplays().prefix(settings.allScreens ? .max : 1)
        let target = url.standardizedFileURL.resolvingSymlinksInPath()
        let scaling: NSImageScaling
        switch settings.fillMode {
        case .fill, .fit: scaling = .scaleProportionallyUpOrDown
        case .center: scaling = .scaleNone
        case .stretch: scaling = .scaleAxesIndependently
        }
        let options: [NSWorkspace.DesktopImageOptionKey: Any] = [
            .imageScaling: NSNumber(value: scaling.rawValue),
            .allowClipping: NSNumber(value: settings.fillMode == .fill),
            .fillColor: NSColor(hex: settings.fillColorHex)
        ]
        var applied = false
        for display in displays {
            if onlyIfDifferent, display.imageURL()?.standardizedFileURL.resolvingSymlinksInPath() == target {
                applied = true
            } else if display.setImage(url, options) {
                applied = true
            }
        }
        return applied
    }

    // MARK: Bing 每日模式

    static func todayString() -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    /// 开启：挂起轮换（记住状态）并立即取今日图；关闭：恢复轮换
    func setDailyMode(_ on: Bool) {
        guard on != settings.dailyMode else { return }
        mutateSettings { $0.dailyMode = on }
        if on {
            rotationSnapshot = (isRunning, isRunning ? remaining : pausedRemaining)
            isRunning = false
            nextChange = nil
            pausedRemaining = nil
            refreshDaily(apply: true)
        } else {
            pendingDailyWallpaper = nil
            nextDailyChange = nil
            dailyError = nil
            if let snap = rotationSnapshot {
                if snap.running {
                    isRunning = true
                    nextChange = Date().addingTimeInterval(snap.remaining ?? settings.intervalSeconds)
                }
                rotationSnapshot = nil
            }
        }
        tickHandler?()
    }

    func refreshDaily(apply: Bool) {
        guard !dailyFetching else { return }
        pendingDailyWallpaper = nil
        dailyFetching = true
        dailyError = nil
        tickHandler?()
        let mkt = settings.dailyMarket
        let res = settings.dailyResolution
        let short = screenShortSide()
        let provider = dailyProvider ?? { m, r, s, comp in
            BingClient.fetch(market: m, resolution: r, screenShortSide: s, completion: comp)
        }
        provider(mkt, res, short) { [weak self] info, err in
            guard let self else { return }
            self.dailyFetching = false
            if let info {
                self.dailyInfo = info
                self.dailyError = nil
                self.nextDailyChange = BingClient.nextMidnight()
                self.ensureBuiltinFolder()
                if apply { self.applyDaily(info) }
            } else {
                self.dailyError = "Bing 取图失败：\(err?.localizedDescription ?? "网络错误") · 30 分钟后重试"
                self.nextDailyChange = Date().addingTimeInterval(1800)
            }
            self.tickHandler?()
        }
    }

    private func applyDaily(_ info: DailyInfo) {
        let url = URL(fileURLWithPath: info.path)
        let exists = FileManager.default.fileExists(atPath: info.path)
        guard exists && applyWallpaper(url) else {
            dailyError = "每日壁纸应用失败：\(info.date)"
            if exists && settings.dailyMode {
                pendingDailyWallpaper = url
                scheduleWallpaperSync()
            }
            return
        }
        recordCurrent(url)
        tickHandler?()
    }

    func showDailyHistory(_ path: String) {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path), applyWallpaper(url) else { return }
        recordCurrent(url)
        tickHandler?()
    }

    // MARK: 文件夹管理

    func addFolders(_ urls: [URL]) {
        var added = 0
        for url in urls {
            let path = url.standardizedFileURL.path
            if settings.folders.contains(where: { $0.path == path }) { continue }
            mutateSettings { $0.folders.append(FolderEntry(path: path)) }
            added += 1
        }
        if added > 0 { rescan() }
    }

    func removeFolder(_ id: UUID) {
        guard let entry = settings.folders.first(where: { $0.id == id }), !entry.isBuiltin else { return }
        mutateSettings { $0.folders.removeAll { $0.id == id } }
        rescan()
    }

    /// Bing 每日缓存作为内置图库源：取到的每日图自动进入轮换池，可随意切换
    func ensureBuiltinFolder() {
        let path = dailyCacheDir.standardizedFileURL.path
        guard !settings.folders.contains(where: { $0.path == path }) else { return }
        mutateSettings { $0.folders.append(FolderEntry(path: path, builtin: true)) }
        rescan()
    }

    func setFolderEnabled(_ id: UUID, _ on: Bool) {
        mutateSettings {
            if let i = $0.folders.firstIndex(where: { $0.id == id }) { $0.folders[i].enabled = on }
        }
        rescan()
    }

    // MARK: 登录自启

    func setLaunchAtLogin(_ on: Bool) {
        if #available(macOS 13.0, *) {
            do {
                if on { try SMAppService.mainApp.register() }
                else { try SMAppService.mainApp.unregister() }
                mutateSettings { $0.launchAtLogin = on }
            } catch {
                lastError = "登录项设置失败：\(error.localizedDescription)"
            }
        }
    }

    private func syncLoginItemStatus() {
        if #available(macOS 13.0, *) {
            let actual = SMAppService.mainApp.status == .enabled
            if actual != settings.launchAtLogin {
                mutateSettings { $0.launchAtLogin = actual }
            }
        }
    }

    // MARK: 派生状态

    var remaining: TimeInterval {
        if settings.dailyMode {
            guard let next = nextDailyChange else { return 0 }
            return max(0, next.timeIntervalSince(now))
        }
        if isRunning, let next = nextChange { return max(0, next.timeIntervalSince(now)) }
        return pausedRemaining ?? 0
    }

    var progress: Double {
        if settings.dailyMode {
            guard nextDailyChange != nil else { return 0 }
            return min(1, max(0, 1 - remaining / 86400))
        }
        guard isRunning || pausedRemaining != nil else { return 0 }
        return min(1, max(0, 1 - remaining / settings.intervalSeconds))
    }

    var armed: Bool { settings.dailyMode || isRunning || pausedRemaining != nil }

    var statusText: String {
        if settings.dailyMode { return dailyFetching ? "每日模式 · 取图中" : "每日模式" }
        if isRunning {
            if settings.pauseWhileMirroring && CGDisplayIsInMirrorSet(CGMainDisplayID()) != 0 { return "投屏中 · 已暂缓" }
            return "运行中"
        }
        return "已暂停"
    }
}