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
    @Published private(set) var dailyHistory: [DailyInfo] = []
    @Published private(set) var dailyFetching = false
    @Published private var dailyFetchError: String?
    @Published private var dailyApplyError: String?
    var dailyError: String? { dailyFetchError ?? dailyApplyError }
    @Published private(set) var nextDailyChange: Date?
    @Published var lastError: String?
    private(set) var scanError: String?
    func dismissError() { lastError = nil; scanError = nil }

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
    let dailyCacheDir: URL
    private var dailyRequest: (id: UUID, day: Date)?
    var clock: () -> Date = { Date() }
    private let offline: Bool
    private let defaults: UserDefaults?

    let prefix: String
    private var bag: [Int] = []
    private var sequentialAttempt: URL?
    private var scanGeneration = UUID()
    private var scanAgain = false
    // 扫描可以被更新的扫描取代，用户的启动/切换意图则由最终结果消费。
    private var pendingStart = false
    private var pendingAdvance = false
    private var suppressSettingsHook = false
    private var timer: Timer?
    private var wallpaperSyncWork: DispatchWorkItem?
    private var pendingDailyWallpaper: URL?
    private var countDate = Store.todayString()

    init(prefix: String = "papercycle", autostart: Bool = true,
         cacheDir: URL = BingClient.cacheDir, offline: Bool = false) {
        self.prefix = prefix
        self.dailyCacheDir = cacheDir.libraryURL
        self.offline = offline
        let defaults = offline ? nil : UserDefaults.standard
        self.defaults = defaults
        if let data = defaults?.data(forKey: "\(prefix).settings.v1"),
           var decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            for i in decoded.folders.indices {
                decoded.folders[i].path = URL(fileURLWithPath: decoded.folders[i].path).libraryURL.path
            }
            var seen = Set<String>()
            decoded.blacklist = decoded.blacklist.map { URL(fileURLWithPath: $0).libraryURL.path }.filter { seen.insert($0).inserted }
            self.settings = decoded
        } else {
            self.settings = AppSettings()
        }
        if let path = defaults?.string(forKey: "\(prefix).current.v1"),
           FileManager.default.fileExists(atPath: path) {
            self.currentURL = URL(fileURLWithPath: path).libraryURL
        }
        if let data = defaults?.data(forKey: "\(prefix).history.v1"),
           let paths = try? JSONDecoder().decode([String].self, from: data) {
            var seen = Set<String>()
            self.history = paths.map { URL(fileURLWithPath: $0).libraryURL }.filter {
                FileManager.default.fileExists(atPath: $0.path) && seen.insert($0.path).inserted
            }
        }
        if defaults?.string(forKey: "\(prefix).today.date") == countDate {
            self.changesToday = defaults?.integer(forKey: "\(prefix).today.count") ?? 0
        }
        if offline {
            wallpaperDisplays = { [] }
            dailyProvider = { _, _, _, done in done(nil, URLError(.notConnectedToInternet)) }
        } else {
            syncLoginItemStatus()
        }
        dailyHistory = BingClient.cachedInfos(in: dailyCacheDir)
        dailyInfo = dailyHistory.first
        if !dailyHistory.isEmpty { ensureBuiltinFolder() }
        rescan()
        if settings.dailyMode {
            rotationSnapshot = (autostart && settings.startOnLaunch, nil)
            refreshDaily(apply: true)
        } else if autostart && settings.startOnLaunch && !settings.folders.isEmpty {
            start()
        }
        guard !offline else { return }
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

    deinit {
        timer?.invalidate()
        wallpaperSyncWork?.cancel()
    }

    // MARK: 设置变更

    private func settingsChanged(from old: AppSettings) {
        if suppressSettingsHook { return }
        persistSettings()
        if old.folders != settings.folders || old.minResolution != settings.minResolution || old.blacklist != settings.blacklist {
            if old.blacklist != settings.blacklist {
                let bl = Set(settings.blacklist)
                images.removeAll { bl.contains($0.path) }
                bag = []
            }
            rescan()
        }
        if old.intervalSeconds != settings.intervalSeconds {
            if let remaining = rotationSnapshot?.remaining {
                rotationSnapshot?.remaining = min(remaining, settings.intervalSeconds)
            } else if isRunning && !pendingStart {
                nextChange = clock().addingTimeInterval(settings.intervalSeconds)
            } else if let pr = pausedRemaining {
                pausedRemaining = min(pr, settings.intervalSeconds)
            }
        }
        if old.order != settings.order { bag = []; sequentialAttempt = nil }
        if old.dailyMarket != settings.dailyMarket || old.dailyResolution != settings.dailyResolution {
            invalidateDailyRequest()
            if settings.dailyMode { refreshDaily(apply: true) }
        }
        if old.fillMode != settings.fillMode || old.fillColorHex != settings.fillColorHex || old.allScreens != settings.allScreens {
            if let cur = currentURL, !applyWallpaper(cur) { lastError = "更新壁纸显示选项失败" }
        }
        tickHandler?()
    }

    private func persistSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            defaults?.set(data, forKey: "\(prefix).settings.v1")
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
        guard !offline, let s = NSScreen.main else { return 1080 }
        return Int(min(s.frame.width, s.frame.height) * s.backingScaleFactor)
    }

    func rescan() {
        // 连续修改来源只排一次后续扫描，旧快照不能发布或消费启动意图。
        if isScanning { scanAgain = true; return }
        let gen = UUID()
        scanGeneration = gen
        let entries = settings.folders
        let minSide = settings.minResolution.minShortSide(screenShortSide: screenShortSide())
        let bl = Set(settings.blacklist)
        isScanning = true
        tickHandler?()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = LibraryScanner.scan(entries: entries, minShortSide: minSide, blacklist: bl)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.scanGeneration == gen else { return }
                if self.scanAgain {
                    self.scanAgain = false
                    self.isScanning = false
                    self.rescan()
                    return
                }
                self.applyScanResult(result)
            }
        }
    }

    /// 同步扫描（测试 / 预览渲染用）
    func rescanSync() {
        scanGeneration = UUID()
        scanAgain = false
        let result = LibraryScanner.scan(entries: settings.folders,
                                         minShortSide: settings.minResolution.minShortSide(screenShortSide: screenShortSide()),
                                         blacklist: Set(settings.blacklist))
        applyScanResult(result)
    }

    private func applyScanResult(_ result: ScanResult) {
        images = result.urls
        folderCounts = result.counts
        isScanning = false
        let fm = FileManager.default
        if let cur = currentURL, !fm.fileExists(atPath: cur.path) { currentURL = nil }
        history.removeAll { !fm.fileExists(atPath: $0.path) }
        dailyHistory.removeAll { !fm.fileExists(atPath: $0.path) }
        if let info = dailyInfo, !fm.fileExists(atPath: info.path) { dailyInfo = dailyHistory.first }
        bag = []
        scanError = result.missing.isEmpty ? nil : "文件夹不存在：\(result.missing.map { ($0 as NSString).lastPathComponent }.joined(separator: "、"))"
        let startAfterScan = pendingStart
        pendingStart = false
        if pendingAdvance {
            pendingAdvance = false
            advance(manual: true)
        } else if isRunning && images.isEmpty {
            if scanError == nil { scanError = "图库为空：请先添加图片文件夹" }
            isRunning = false
            nextChange = nil
            pausedRemaining = nil
        } else if startAfterScan && isRunning {
            bootstrap()
        }
        tickHandler?()
    }

    // MARK: 运行控制

    func start() {
        guard !settings.dailyMode, !isRunning else { return }
        isRunning = true
        pausedRemaining = nil
        lastError = nil
        if isScanning || images.isEmpty {
            pendingStart = true
            if !isScanning { rescan() }
        } else {
            bootstrap()
        }
        tickHandler?()
    }

    private func bootstrap() {
        if settings.changeOnStart {
            advance(manual: false)
        } else {
            nextChange = clock().addingTimeInterval(settings.intervalSeconds)
        }
    }

    /// 暂停：冻结剩余时间，不清零、不换图
    func pause() {
        guard isRunning else { return }
        pendingStart = false
        now = clock()
        pausedRemaining = max(0, nextChange?.timeIntervalSince(now) ?? settings.intervalSeconds)
        isRunning = false
        nextChange = nil
        tickHandler?()
    }

    /// 继续：从冻结的剩余时间接着倒计时，不立即换图
    func resume() {
        guard !settings.dailyMode, !isRunning else { return }
        now = clock()
        isRunning = true
        nextChange = now.addingTimeInterval(pausedRemaining ?? settings.intervalSeconds)
        pausedRemaining = nil
        if images.isEmpty && !isScanning { rescan() }
        tickHandler?()
    }

    func toggleRunning() {
        if isRunning { pause() }
        else if pausedRemaining != nil { resume() }
        else { start() }
    }

    /// 测试钩子：自测不跑 runloop 时手动同步时钟
    func syncNow() { now = clock() }

    func tick() {
        let previous = now
        now = clock()
        if !Calendar.current.isDate(previous, inSameDayAs: now) {
            changesToday = 0
            countDate = Store.todayString(now)
        }
        if settings.dailyMode {
            // 午夜或唤醒时，昨日的在途请求不能阻塞今天的取图。
            let due = dailyRequest.map { $0.day != Calendar.current.startOfDay(for: now) }
                ?? (nextDailyChange.map { now >= $0 } ?? true)
            if due {
                refreshDaily(apply: true)
            }
            tickHandler?()
            return
        }
        if isRunning, let next = nextChange, now >= next {
            if !offline && settings.pauseWhileMirroring && CGDisplayIsInMirrorSet(CGMainDisplayID()) != 0 {
                nextChange = now.addingTimeInterval(20)   // 投屏/镜像中：稍后再试
            } else {
                advance(manual: false)
            }
        }
        tickHandler?()
    }

    @objc private func didWake() {
        tick()
        screensChanged()
    }

    @objc private func screensChanged() {
        if currentURL != nil || pendingDailyWallpaper != nil { scheduleWallpaperSync() }
    }

    private func scheduleWallpaperSync(after delay: TimeInterval = 0.5, passes: Int = 4) {
        guard !offline else { return }  // 离线测试显式推进重试，无定时器竞态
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

    func syncWallpaper() {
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
        guard !settings.dailyMode else { return }
        if isScanning {
            if manual {
                if dailyFetching { invalidateDailyRequest() }
                pendingAdvance = true
            }
            return
        }
        let fm = FileManager.default
        let valid = images.filter { fm.fileExists(atPath: $0.path) }
        if valid.count != images.count { images = valid; bag = []; rescan() }
        guard !images.isEmpty else {
            if scanError == nil { scanError = "没有可用的图片，请先添加文件夹并扫描" }
            if isRunning { pause() }
            tickHandler?()
            return
        }
        let currentIdx = currentURL.flatMap { images.firstIndex(of: $0) }
        let idx: Int
        switch settings.order {
        case .sequential:
            // 写屏失败仍推进下一次尝试的位置，不提交当前图、历史和统计。
            let last = sequentialAttempt.flatMap { images.firstIndex(of: $0) } ?? currentIdx
            idx = RotationLogic.sequentialNext(current: last, count: images.count)
            sequentialAttempt = images[idx]
        case .shuffle:
            if bag.isEmpty { bag = RotationLogic.refillBag(count: images.count, avoiding: currentIdx) }
            idx = bag.removeLast()
        }
        setWallpaper(to: images[idx], manual: manual)
    }

    /// 应用指定图片（图库点击 / 历史回退 / 轮换）
    func setWallpaper(to target: URL, manual: Bool = true) {
        let url = target.libraryURL
        if manual && dailyFetching {
            invalidateDailyRequest()
            if settings.dailyMode { nextDailyChange = BingClient.nextMidnight(after: clock()) }
        }
        guard FileManager.default.fileExists(atPath: url.path), applyWallpaper(url) else {
            lastError = "设置壁纸失败：\(url.lastPathComponent)"
            if isRunning { nextChange = clock().addingTimeInterval(settings.intervalSeconds) }
            tickHandler?()
            return
        }
        recordCurrent(url)
        tickHandler?()
    }

    /// 记录当前壁纸 / 历史 / 统计（轮换与每日模式共用）
    private func recordCurrent(_ url: URL) {
        if pendingDailyWallpaper == url || dailyInfo?.path == url.path { dailyApplyError = nil }
        pendingDailyWallpaper = nil
        pendingStart = false
        pendingAdvance = false
        lastError = nil
        now = clock()
        if isRunning {
            nextChange = now.addingTimeInterval(settings.intervalSeconds)
        } else if !settings.dailyMode {
            pausedRemaining = settings.intervalSeconds
        }
        sequentialAttempt = nil
        currentURL = url
        history.removeAll { $0 == url }
        history.insert(url, at: 0)
        if history.count > 24 { history.removeLast(history.count - 24) }
        defaults?.set(url.path, forKey: "\(prefix).current.v1")
        if let data = try? JSONEncoder().encode(history.map { $0.path }) {
            defaults?.set(data, forKey: "\(prefix).history.v1")
        }
        bumpTodayCount()
        changeHandler?()
    }

    private func bumpTodayCount() {
        let today = Store.todayString(now)
        if countDate != today {
            countDate = today
            changesToday = 0
        }
        defaults?.set(today, forKey: "\(prefix).today.date")
        changesToday += 1
        defaults?.set(changesToday, forKey: "\(prefix).today.count")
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
        mutateBlacklistAdd(cur.path)
        if !settings.dailyMode { advance(manual: true) }
    }

    func mutateBlacklistAdd(_ input: String) {
        let path = URL(fileURLWithPath: input).libraryURL.path
        guard !settings.blacklist.contains(path) else { return }
        settings.blacklist.append(path)
    }

    func removeFromBlacklist(_ input: String) {
        let path = URL(fileURLWithPath: input).libraryURL.path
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
        var options: [NSWorkspace.DesktopImageOptionKey: Any] = [
            .imageScaling: NSNumber(value: scaling.rawValue),
            .allowClipping: NSNumber(value: settings.fillMode == .fill)
        ]
        if !offline { options[.fillColor] = NSColor(hex: settings.fillColorHex) }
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

    static func todayString(_ date: Date = Date()) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    /// 开启：挂起轮换（记住状态）并立即取今日图；关闭：恢复轮换
    func setDailyMode(_ on: Bool) {
        guard on != settings.dailyMode else { return }
        now = clock()
        invalidateDailyRequest()
        if on {
            let left = nextChange.map { max(0, $0.timeIntervalSince(now)) } ?? pausedRemaining
            rotationSnapshot = (isRunning, left)
            pendingStart = false
            pendingAdvance = false
            isRunning = false
            nextChange = nil
            pausedRemaining = nil
            mutateSettings { $0.dailyMode = true }
            refreshDaily(apply: true)
        } else {
            mutateSettings { $0.dailyMode = false }
            nextDailyChange = nil
            if let snap = rotationSnapshot {
                isRunning = snap.running
                if snap.running {
                    nextChange = now.addingTimeInterval(snap.remaining ?? settings.intervalSeconds)
                } else {
                    pausedRemaining = snap.remaining
                }
                rotationSnapshot = nil
            }
        }
        tickHandler?()
    }

    private func invalidateDailyRequest() {
        dailyRequest = nil
        dailyFetching = false
        pendingDailyWallpaper = nil
        dailyFetchError = nil
        dailyApplyError = nil
    }

    func refreshDaily(apply: Bool) {
        invalidateDailyRequest()
        let request = UUID()
        let day = Calendar.current.startOfDay(for: clock())
        dailyRequest = (request, day)
        dailyFetching = true
        tickHandler?()
        let mkt = settings.dailyMarket
        let res = settings.dailyResolution
        let short = screenShortSide()
        let directory = dailyCacheDir
        let provider = dailyProvider ?? { m, r, s, comp in
            BingClient.fetch(market: m, resolution: r, screenShortSide: s, directory: directory, completion: comp)
        }
        provider(mkt, res, short) { [weak self] info, err in
            guard let self else { return }
            let completed = self.clock()
            let active = self.dailyRequest?.id == request
            let auto = self.settings.dailyMode
            let crossedDay = auto && day != Calendar.current.startOfDay(for: completed)
            let cached = info.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0.normalized : nil }
            // 旧请求也可能已落盘。只更新缓存与图库，不接管新请求、桌面或调度。
            if let cached {
                self.indexDaily(cached, active: active && !crossedDay)
            }
            guard active else { return }
            // 回调也可能先于唤醒通知到达。以本地发起日判断，不比较不同市场的图片日期。
            if crossedDay {
                self.refreshDaily(apply: true)
                return
            }
            self.dailyRequest = nil
            self.dailyFetching = false
            if let cached {
                self.dailyInfo = cached
                self.nextDailyChange = auto ? BingClient.nextMidnight(after: completed) : nil
                if apply { self.applyDaily(cached) }
            } else {
                let reason = err?.localizedDescription ?? (info == nil ? "网络错误" : "缓存文件不存在")
                self.dailyFetchError = "Bing 取图失败：\(reason)" + (auto ? " · 30 分钟后重试" : "")
                self.nextDailyChange = auto ? completed.addingTimeInterval(1800) : nil
            }
            self.tickHandler?()
        }
    }

    private func indexDaily(_ info: DailyInfo, active: Bool) {
        if active || !dailyHistory.contains(where: { $0.path == info.path }) {
            dailyHistory.removeAll { $0.path == info.path }
            let index = dailyHistory.firstIndex { active ? $0.date <= info.date : $0.date < info.date }
            dailyHistory.insert(info, at: index ?? dailyHistory.endIndex)
        }
        let source = ensureBuiltinFolder()
        // 大图库全量扫描可能很慢。先按同一套过滤规则加入新文件，再校准排序、去重和归属。
        let file = URL(fileURLWithPath: info.path)
        if source.enabled && file.deletingLastPathComponent().path == source.path && !images.contains(where: { $0.path == file.path }) {
            let minSide = settings.minResolution.minShortSide(screenShortSide: screenShortSide())
            let hit = LibraryScanner.scan(entries: [FolderEntry(path: file.path)], minShortSide: minSide,
                                          blacklist: Set(settings.blacklist))
            if !hit.urls.isEmpty {
                images.insert(file, at: 0)
                folderCounts[source.id, default: 0] += 1
                bag = []
            }
        }
        rescan()
    }

    private func applyDaily(_ info: DailyInfo) {
        let url = URL(fileURLWithPath: info.path)
        guard applyWallpaper(url) else {
            dailyApplyError = "每日壁纸应用失败：\(info.date)"
            if settings.dailyMode {
                pendingDailyWallpaper = url
                scheduleWallpaperSync()
            }
            return
        }
        recordCurrent(url)
    }

    func showDailyHistory(_ path: String) {
        setWallpaper(to: URL(fileURLWithPath: path))
    }

    // MARK: 文件夹管理

    func addFolders(_ urls: [URL]) {
        var added = 0
        for url in urls {
            let path = url.libraryURL.path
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
    @discardableResult
    private func ensureBuiltinFolder() -> FolderEntry {
        let path = dailyCacheDir.path
        if let i = settings.folders.firstIndex(where: { $0.path == path }) {
            if !settings.folders[i].isBuiltin { mutateSettings { $0.folders[i].builtin = true } }
            return settings.folders[i]
        }
        let entry = FolderEntry(path: path, builtin: true)
        mutateSettings { $0.folders.append(entry) }
        return entry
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
            if !offline && settings.pauseWhileMirroring && CGDisplayIsInMirrorSet(CGMainDisplayID()) != 0 { return "投屏中 · 已暂缓" }
            return "运行中"
        }
        return "已暂停"
    }
}