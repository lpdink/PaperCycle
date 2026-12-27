import AppKit
import WebKit

/// 自测：扫描 / 轮换逻辑 / 设置持久化 / 缩略图 / 壁纸 API 往返（写后立刻恢复原壁纸）
enum SelfTest {
    static func run() -> Bool {
        var allPass = true
        func check(_ name: String, _ cond: Bool) {
            print((cond ? "PASS " : "FAIL ") + name)
            allPass = allPass && cond
        }
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.libraryURL.appendingPathComponent("papercycle-selftest-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }

        // 1. 间隔换算
        var s = AppSettings()
        s.intervalValue = 30; s.intervalUnit = .minutes
        check("interval 30min = 1800s", s.intervalSeconds == 1800)
        s.intervalValue = 2; s.intervalUnit = .hours
        check("interval 2h = 7200s", s.intervalSeconds == 7200)
        s.intervalValue = 1; s.intervalUnit = .seconds
        check("interval clamp >= 5s", s.intervalSeconds == 5)

        // 2. 顺序轮换
        check("sequential wrap", RotationLogic.sequentialNext(current: 4, count: 5) == 0)
        check("sequential first", RotationLogic.sequentialNext(current: nil, count: 5) == 0)

        // 3. 洗牌袋：一轮不重复 + 不立即重复
        var bagOK = true
        var noImmediate = true
        var bag: [Int] = []
        var last: Int? = nil
        for _ in 0..<200 {
            if bag.isEmpty { bag = RotationLogic.refillBag(count: 7, avoiding: last) }
            let idx = bag.removeLast()
            if let l = last, l == idx { noImmediate = false }
            last = idx
        }
        for round in 0..<20 {
            let b = RotationLogic.refillBag(count: 7, avoiding: round % 7)
            if Set(b) != Set(0..<7) { bagOK = false }
            if b.last == round % 7 { bagOK = false }
        }
        check("shuffle bag is permutation & avoids current", bagOK)
        check("shuffle no immediate repeat over 200 draws", noImmediate)

        // 4. 扫描：格式 / 递归 / 隐藏文件 / 去重 / 分辨率过滤 / 黑名单
        let lib = tmp.appendingPathComponent("lib")
        let made = DemoArt.makeLibrary(in: lib)
        check("demo library created 8 images", made.count == 8)
        let entry = FolderEntry(path: lib.path)
        let r1 = LibraryScanner.scan(entries: [entry], minShortSide: nil, blacklist: [])
        check("scan finds 9 (8 + tiny, skips hidden/txt)", r1.urls.count == 9)
        check("scan per-folder count", r1.counts[entry.id] == 9)
        let r2 = LibraryScanner.scan(entries: [entry], minShortSide: 1080, blacklist: [])
        check("min-res 1080 keeps 6", r2.urls.count == 6)
        check("min-res skipped 3", r2.skippedLowRes == 3)
        let r3 = LibraryScanner.scan(entries: [entry, FolderEntry(path: lib.path)], minShortSide: nil, blacklist: [])
        check("dedupe across folders", r3.urls.count == 9)
        let blPath = r1.urls[0].standardizedFileURL.path
        let r4 = LibraryScanner.scan(entries: [entry], minShortSide: nil, blacklist: [blPath])
        check("blacklist excluded", r4.urls.count == 8 && !r4.urls.contains { $0.standardizedFileURL.path == blPath })
        let r5 = LibraryScanner.scan(entries: [FolderEntry(path: tmp.appendingPathComponent("nope").path)], minShortSide: nil, blacklist: [])
        check("missing folder reported", r5.missing.count == 1)

        // 5. 设置编解码往返
        s.folders = [entry]; s.blacklist = [blPath]; s.fillMode = .fit; s.order = .sequential
        if let data = try? JSONEncoder().encode(s),
           let back = try? JSONDecoder().decode(AppSettings.self, from: data) {
            check("settings codable roundtrip", back == s)
        } else { check("settings codable roundtrip", false) }

        // 6. 缩略图
        if let thumb = ThumbCache.shared.preloadSync(r1.urls[0], 220) {
            check("thumbnail generated <= 220px", max(thumb.size.width, thumb.size.height) <= 221)
        } else { check("thumbnail generated <= 220px", false) }

        // 7. 引擎（注入 apply，不碰真实壁纸）
        let prefix = "papercycle.selftest.\(UUID().uuidString)"
        let store = Store(prefix: prefix, autostart: false, cacheDir: tmp.appendingPathComponent("empty-cache"))
        var applied: [URL] = []
        store.overrideWallpaperWrite { url in applied.append(url); return true }
        store.mutateSettingsForTest { $0.folders = [entry] }
        store.rescanSync()
        check("store scan loads 9", store.images.count == 9)
        store.settings.changeOnStart = true
        store.start()
        check("start applies immediately", store.isRunning && applied.count == 1 && store.currentURL == applied[0])
        check("next scheduled", store.nextChange != nil)
        var seq: [URL] = []
        for _ in 0..<40 { store.advance(manual: true); if let c = store.currentURL { seq.append(c) } }
        var immediateRepeat = false
        for i in 1..<seq.count where seq[i] == seq[i - 1] { immediateRepeat = true }
        check("engine no immediate repeat", !immediateRepeat)
        check("engine covers library", Set(seq).count >= 8)
        check("history recorded", store.history.count >= 2)
        let before = store.currentURL
        store.previous()
        check("previous restores older", store.currentURL != before && store.history.first == store.currentURL)
        store.syncNow()
        store.pause()
        check("pause clears schedule", !store.isRunning && store.nextChange == nil)
        // 暂停冻结 / 继续不立即换图
        let appliedBeforeResume = applied.count
        store.resume()
        store.syncNow()
        check("resume no immediate change", store.isRunning && applied.count == appliedBeforeResume)
        check("resume continues countdown", store.remaining > 0 && store.remaining <= store.settings.intervalSeconds)
        store.pause()
        let frozen = store.remaining
        check("pause freezes remaining", frozen > 0)
        store.resume()
        check("resume preserves frozen remaining", abs(store.remaining - frozen) < 0.5)
        store.pause()
        let appliedBeforeManual = applied.count
        store.advance(manual: true)
        check("manual change while paused refills frozen", applied.count == appliedBeforeManual + 1 && store.pausedRemaining == store.settings.intervalSeconds)
        store.resume()
        let blacklisted = store.currentURL!.standardizedFileURL.path
        store.blacklistCurrent()
        let blacklistDeadline = Date().addingTimeInterval(3)
        while store.isScanning && Date() < blacklistDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        check("blacklist removes & advances", !store.isScanning && store.settings.blacklist.contains(blacklisted) && store.currentURL != nil && store.currentURL?.standardizedFileURL.path != blacklisted)
        store.removeFromBlacklist(blacklisted)
        check("unblacklist rescans", !store.settings.blacklist.contains(blacklisted))
        for key in ["settings.v1", "current.v1", "history.v1", "today.date", "today.count"] {
            UserDefaults.standard.removeObject(forKey: "\(prefix).\(key)")
        }

        // 8. 壁纸 API 往返：设置测试图 → 校验 → 恢复原壁纸与选项
        if let screen = NSScreen.main, let original = NSWorkspace.shared.desktopImageURL(for: screen) {
            let originalOptions = NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:]
            let testImg = tmp.appendingPathComponent("wall-test.png")
            if DemoArt.writeImage(to: testImg, width: 640, height: 360, seed: 2) {
                var roundtrip = false
                var restored = false
                do {
                    // macOS 26+ 壁纸写入为异步：轮询读回直至生效
                    func waitURL(_ target: URL, _ seconds: Double) -> Bool {
                        let end = Date().addingTimeInterval(seconds)
                        while Date() < end {
                            if NSWorkspace.shared.desktopImageURL(for: screen)?.resolvingSymlinksInPath() == target.resolvingSymlinksInPath() { return true }
                            Thread.sleep(forTimeInterval: 0.1)
                        }
                        return false
                    }
                    try NSWorkspace.shared.setDesktopImageURL(testImg, for: screen, options: [:])
                    roundtrip = waitURL(testImg, 4)
                    try NSWorkspace.shared.setDesktopImageURL(original, for: screen, options: originalOptions)
                    restored = waitURL(original, 4)
                } catch { }
                check("wallpaper API roundtrip", roundtrip)
                check("original wallpaper restored", restored)
            }
        } else {
            print("SKIP wallpaper roundtrip (no static wallpaper on main screen)")
        }

        // 8b. Bing 每日：纯逻辑
        check("bing date basic→iso", BingClient.dateString(fromBasic: "20261212") == "2026-12-12")
        check("bing uhd url", BingClient.imageURL(market: "en-US", urlbase: "/th?id=OHR.X_1", resolution: "uhd", screenShortSide: 1080).absoluteString.hasSuffix("_UHD.jpg"))
        check("bing 1080 url", BingClient.imageURL(market: "en-US", urlbase: "/th?id=OHR.X_1", resolution: "1080", screenShortSide: 2160).absoluteString.hasSuffix("_1920x1080.jpg"))
        check("bing screen adaptive", BingClient.imageURL(market: "zh-CN", urlbase: "/th?id=OHR.X_1", resolution: "screen", screenShortSide: 1440).absoluteString.hasSuffix("_1920x1080.jpg")
              && BingClient.imageURL(market: "zh-CN", urlbase: "/th?id=OHR.X_1", resolution: "screen", screenShortSide: 2160).absoluteString.hasSuffix("_UHD.jpg"))
        check("bing zh-CN host", BingClient.imageURL(market: "zh-CN", urlbase: "/th?id=OHR.X_1", resolution: "uhd", screenShortSide: 1080).absoluteString.hasPrefix("https://cn.bing.com"))
        let fixture = #"{"images":[{"urlbase":"/th?id=OHR.Test_ZH-CN1","enddate":"20261212","title":"标题","copyright":"© 测试"}]}"#
        if let parsed = BingClient.parseArchive(fixture.data(using: .utf8)!, market: "zh-CN") {
            check("bing archive parse", parsed.urlbase == "/th?id=OHR.Test_ZH-CN1" && parsed.date == "2026-12-12" && parsed.copyright == "© 测试")
        } else { check("bing archive parse", false) }
        let today = Date()
        let nm = BingClient.nextMidnight(after: today)
        let nc = Calendar.current.dateComponents([.hour, .minute, .second], from: nm)
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: today)!
        check("bing next midnight", nc.hour == 0 && nc.minute == 0 && nc.second == 0 && Calendar.current.isDate(nm, inSameDayAs: tomorrow))

        // 8c. Bing 每日引擎（注入 provider，不依赖网络）
        let prefix2 = "papercycle.selftest2.\(UUID().uuidString)"
        let bingCache = tmp.appendingPathComponent("bingcache")
        try? FileManager.default.createDirectory(at: bingCache, withIntermediateDirectories: true)
        let st2 = Store(prefix: prefix2, autostart: false, cacheDir: bingCache)
        let dailyImg = bingCache.appendingPathComponent("daily-demo.jpg")
        _ = DemoArt.writeImage(to: dailyImg, width: 1920, height: 1080, seed: 9)
        var nextDailyImage = dailyImg
        st2.dailyProvider = { m, _, _, comp in
            comp(DailyInfo(date: Store.todayString(), title: "演示每日图", copyright: "© Demo",
                           path: nextDailyImage.path, sourceURL: "https://example.com/x.jpg", market: m), nil)
        }
        var displayCount = 2
        var desktopImages: [URL?] = [nil, nil]
        var dropFirstExternalWrite = true
        st2.wallpaperDisplays = {
            (0..<displayCount).map { index in
                Store.WallpaperDisplay(imageURL: { desktopImages[index] }, setImage: { url, _ in
                    if index == 1 && url == dailyImg && dropFirstExternalWrite {
                        dropFirstExternalWrite = false
                    } else {
                        desktopImages[index] = url
                    }
                    return true
                })
            }
        }
        func waitForDesktop(_ ready: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(3)
            while !ready() && Date() < end {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            return ready()
        }
        st2.mutateSettingsForTest { $0.folders = [entry] }
        st2.rescanSync()
        st2.start()
        st2.setDailyMode(true)
        check("daily suspends rotation", st2.settings.dailyMode && !st2.isRunning)
        check("daily fetch+apply", st2.dailyInfo != nil && st2.currentURL?.path == dailyImg.path)
        st2.rescanSync()
        check("daily auto-joins library", st2.settings.folders.contains(where: { $0.isBuiltin && $0.path == bingCache.standardizedFileURL.path })
              && st2.images.contains(where: { $0.standardizedFileURL == dailyImg.standardizedFileURL }))
        let builtinID = st2.settings.folders.first(where: { $0.isBuiltin })!.id
        check("builtin count owns daily file", st2.folderCounts[builtinID] == 1)
        st2.removeFolder(builtinID)
        check("builtin folder not removable", st2.settings.folders.contains(where: { $0.id == builtinID }))
        check("daily schedules midnight", st2.nextDailyChange == BingClient.nextMidnight())
        check("daily update retries a dropped external display write", desktopImages[1] != dailyImg
              && waitForDesktop { desktopImages[1] == dailyImg })

        displayCount = 1
        nextDailyImage = r1.urls[0]
        st2.refreshDaily(apply: true)
        check("daily update while unplugged only reaches the connected display",
              desktopImages == [nextDailyImage, dailyImg])
        let changesAfterRefresh = st2.changesToday
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { displayCount = 2 }
        check("late external display inherits current daily wallpaper", waitForDesktop { desktopImages[1] == nextDailyImage })
        check("display catch-up preserves daily schedule and change count",
              st2.nextDailyChange == BingClient.nextMidnight() && st2.changesToday == changesAfterRefresh)

        displayCount = 0
        nextDailyImage = dailyImg
        st2.refreshDaily(apply: true)
        check("daily with no displays awaits application", st2.currentURL != dailyImg && st2.dailyError != nil)
        displayCount = 2
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        check("screen wake applies the pending daily image", waitForDesktop { st2.currentURL == dailyImg }
              && desktopImages == [dailyImg, dailyImg] && st2.dailyError == nil)

        st2.settings.allScreens = false
        desktopImages = [r1.urls[0], r1.urls[0]]
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        check("wake honors main-display-only setting", waitForDesktop { desktopImages[0] == dailyImg }
              && desktopImages[1] == r1.urls[0])
        st2.setDailyMode(false)
        check("exit daily restores rotation", !st2.settings.dailyMode && st2.isRunning)
        st2.dailyProvider = { _, _, _, comp in comp(nil, NSError(domain: "test", code: 1)) }
        st2.setDailyMode(true)
        check("daily failure retries 30min", st2.dailyError != nil && abs(st2.nextDailyChange!.timeIntervalSinceNow - 1800) < 3)
        st2.setDailyMode(false)
        for key in ["settings.v1", "current.v1", "history.v1", "today.date", "today.count"] {
            UserDefaults.standard.removeObject(forKey: "\(prefix2).\(key)")
        }

        // 8d. Bing 真实网络取图（离线则 SKIP）
        var liveInfo: DailyInfo?
        var liveErr: Error?
        var liveDone = false
        BingClient.fetch(market: "zh-CN", resolution: "1080", screenShortSide: 1080) { info, err in
            liveInfo = info; liveErr = err; liveDone = true
        }
        let liveEnd = Date().addingTimeInterval(40)
        while !liveDone && Date() < liveEnd {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        if liveDone, let info = liveInfo {
            let size = LibraryScanner.pixelSize(of: URL(fileURLWithPath: info.path))
            check("bing live fetch+download", FileManager.default.fileExists(atPath: info.path) && (size?.w ?? 0) >= 1920)
            check("bing live meta", !info.copyright.isEmpty && info.date == Store.todayString())
        } else if liveErr != nil {
            print("SKIP bing live fetch (network unavailable)")
        } else {
            check("bing live fetch+download", false)
        }

        // 9. 倒计时格式化
        check("format 90s = 01:30", formatRemaining(90) == "01:30")
        check("format 3661s = 1:01:01", formatRemaining(3661) == "1:01:01")

        print(allPass ? "SELFTEST PASS" : "SELFTEST FAIL")
        return allPass
    }
}

extension Store {
    func printTestPaths() {
        print("scanning=\(isScanning) folders=\(settings.folders) counts=\(folderCounts) blacklist=\(settings.blacklist)")
        print("gallery=\(images.map { $0.path }) current=\(currentURL?.path ?? "") history=\(history.map { $0.path })")
        print("daily=\(dailyInfo?.path ?? "") archive=\(dailyHistory.map { $0.path }) errors=\([lastError, scanError, dailyError].compactMap { $0 })")
    }

    func overrideWallpaperWrite(_ apply: @escaping (URL) -> Bool) {
        var current: URL?
        wallpaperDisplays = {
            [WallpaperDisplay(imageURL: { current }, setImage: { url, _ in
                guard apply(url) else { return false }
                current = url
                return true
            })]
        }
    }

    func mutateSettingsForTest(_ block: (inout AppSettings) -> Void) {
        block(&settings)
    }
}

// MARK: - 离屏预览渲染（视觉 QA：WKWebView 快照）

func renderPreviews(outDir: String) {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let fm = FileManager.default
    try? fm.createDirectory(atPath: outDir, withIntermediateDirectories: true)
    let tmp = fm.temporaryDirectory.libraryURL.appendingPathComponent("papercycle-preview-\(UUID().uuidString)")
    let lib = tmp.appendingPathComponent("Aurora Demo Wallpapers")
    let urls = DemoArt.makeLibrary(in: lib)
    defer { try? fm.removeItem(at: tmp) }

    let previewCache = tmp.appendingPathComponent("bingcache")
    try? FileManager.default.createDirectory(at: previewCache, withIntermediateDirectories: true)
    let store = Store(prefix: "papercycle.preview.\(UUID().uuidString)", autostart: false, cacheDir: previewCache)
    store.overrideWallpaperWrite { _ in true }
    let dailyDemo = previewCache.appendingPathComponent("bing-daily-demo.jpg")
    _ = DemoArt.writeImage(to: dailyDemo, width: 1920, height: 1080, seed: 9)
    store.dailyProvider = { m, _, _, comp in
        comp(DailyInfo(date: Store.todayString(), title: "山脊之上的晨光", copyright: "© Demo/Getty Images",
                       path: dailyDemo.path, sourceURL: "https://example.com/x.jpg", market: m), nil)
    }
    store.settings.folders = [FolderEntry(path: lib.path)]
    store.settings.intervalValue = 30
    store.settings.intervalUnit = .minutes
    store.rescanSync()
    for u in urls.prefix(6).reversed() { store.setWallpaper(to: u) }
    store.start()

    // 同步预载缩略图数据，保证快照时图像已就绪
    for u in store.images {
        ThumbCache.shared.preloadDataSync(u, 240)
        ThumbCache.shared.preloadDataSync(u, 180)
        ThumbCache.shared.preloadDataSync(u, 140)
    }
    for u in store.history { ThumbCache.shared.preloadDataSync(u, 140) }
    if let cur = store.currentURL {
        ThumbCache.shared.preloadDataSync(cur, 760)
        ThumbCache.shared.preloadDataSync(cur, 900)
    }
    ThumbCache.shared.preloadDataSync(dailyDemo, 760)
    ThumbCache.shared.preloadDataSync(dailyDemo, 900)
    ThumbCache.shared.preloadDataSync(dailyDemo, 140)

    func spin(_ seconds: Double) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
    }

    func snap(mode: String, tab: String?, size: NSSize, name: String) {
        let panel = WebPanelController(store: store, mode: mode)
        var loaded = false
        panel.onReady = { loaded = true }
        let win = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
                           styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = panel.view
        panel.view.frame = NSRect(origin: .zero, size: size)
        win.orderFront(nil)
        let deadline = Date().addingTimeInterval(8)
        while !loaded && Date() < deadline { spin(0.05) }
        panel.pushState()
        if let tab {
            panel.webView.evaluateJavaScript("window.__pcSetTab('\(tab)');", completionHandler: nil)
        }
        spin(1.2)   // 等缩略图 scheme 响应与布局
        panel.pushState()   // 快照前取最新状态（渲染 harness 未接 tickHandler）
        spin(0.4)
        var done = false
        panel.webView.takeSnapshot(with: nil) { image, _ in
            if let image,
               let tiff = image.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff),
               let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: URL(fileURLWithPath: outDir).appendingPathComponent(name))
                print("RENDERED \(name)")
            } else {
                print("SNAPSHOT FAIL \(name)")
            }
            done = true
        }
        let d2 = Date().addingTimeInterval(8)
        while !done && Date() < d2 { spin(0.05) }
        win.orderOut(nil)
    }

    snap(mode: "popover", tab: "wallpaper", size: NSSize(width: 380, height: 620), name: "popover-wallpaper.png")
    snap(mode: "popover", tab: "library", size: NSSize(width: 380, height: 620), name: "popover-library.png")
    snap(mode: "popover", tab: "settings", size: NSSize(width: 380, height: 620), name: "popover-settings.png")
    store.setDailyMode(true)
    snap(mode: "popover", tab: "wallpaper", size: NSSize(width: 380, height: 620), name: "popover-daily.png")
    store.setDailyMode(false)
    snap(mode: "window", tab: nil, size: NSSize(width: 1000, height: 2300), name: "window-full.png")
    store.pause()
    snap(mode: "popover", tab: "wallpaper", size: NSSize(width: 380, height: 620), name: "popover-paused.png")
    store.resume()

    let empty = Store(prefix: "papercycle.preview.empty.\(UUID().uuidString)", autostart: false, cacheDir: tmp.appendingPathComponent("empty-cache"))
    empty.overrideWallpaperWrite { _ in true }
    let panel = WebPanelController(store: empty, mode: "popover")
    var loaded = false
    panel.onReady = { loaded = true }
    let win = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 380, height: 620),
                       styleMask: [.borderless], backing: .buffered, defer: false)
    win.contentView = panel.view
    win.orderFront(nil)
    let deadline = Date().addingTimeInterval(8)
    while !loaded && Date() < deadline { spin(0.05) }
    panel.pushState()
    spin(0.6)
    var done = false
    panel.webView.takeSnapshot(with: nil) { image, _ in
        if let image, let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: outDir).appendingPathComponent("popover-empty.png"))
            print("RENDERED popover-empty.png")
        }
        done = true
    }
    let d2 = Date().addingTimeInterval(8)
    while !done && Date() < d2 { spin(0.05) }
    win.orderOut(nil)

    interactionChecks(store: store, spin: spin)

    for key in ["settings.v1", "current.v1", "history.v1", "today.date", "today.count"] {
        UserDefaults.standard.removeObject(forKey: "\(store.prefix).\(key)")
        UserDefaults.standard.removeObject(forKey: "\(empty.prefix).\(key)")
    }
}

func js0(_ panel: WebPanelController, _ code: String) -> String {
    var out = ""
    var done = false
    panel.webView.evaluateJavaScript(code) { v, _ in out = String(describing: v ?? "nil"); done = true }
    let d = Date().addingTimeInterval(4)
    while !done && Date() < d {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.03))
    }
    return out
}

/// 真实点击链路 QA：JS 点击 → bridge → Store → 状态回推 → DOM 更新
func interactionChecks(store: Store, spin: (Double) -> Void) {
    var pass = true
    func check(_ name: String, _ ok: Bool) {
        print((ok ? "PASS " : "FAIL ") + name)
        pass = pass && ok
    }
    let panel = WebPanelController(store: store, mode: "popover")
    let previousHandler = store.tickHandler
    store.tickHandler = { [weak panel] in panel?.pushState() }
    defer { store.tickHandler = previousHandler }
    var loaded = false
    panel.onReady = { loaded = true }
    let win = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 380, height: 620),
                       styleMask: [.borderless], backing: .buffered, defer: false)
    win.contentView = panel.view
    win.orderFront(nil)
    let deadline = Date().addingTimeInterval(8)
    while !loaded && Date() < deadline { spin(0.05) }
    panel.pushState()
    spin(0.4)
    _ = js0(panel, """
      window.__tap = sel => {
        const el = document.querySelector(sel);
        if(!el) return 'missing';
        const r = el.getBoundingClientRect();
        const o = {bubbles:true, clientX:r.x+2, clientY:r.y+2, pointerId:1};
        el.dispatchEvent(new PointerEvent('pointerdown', o));
        el.dispatchEvent(new PointerEvent('pointerup', o));
        return 'ok';
      };
      'ok'
    """)

    func js(_ code: String) -> String {
        var out = ""
        var done = false
        panel.webView.evaluateJavaScript(code) { v, _ in
            out = String(describing: v ?? "nil")
            done = true
        }
        let d = Date().addingTimeInterval(4)
        while !done && Date() < d { spin(0.03) }
        return out
    }

    func jsTrue(_ code: String) -> Bool {
        let s = js(code)
        return s == "true" || s == "1"
    }

    let before = store.changesToday
    _ = js("__tap('[data-cmd=\"next\"]')")
    spin(0.5)
    check("click 立即更换 advances wallpaper", store.changesToday == before + 1)

    _ = js("__tap('[data-tab=\"library\"]')")
    spin(0.3)
    check("tab switch renders library", jsTrue("document.getElementById('tabbody').innerHTML.includes('图片源')"))

    let target = store.images[0].path
    _ = js("__tap('#tabbody [data-cmd=\"set\"]')")
    spin(0.5)
    check("gallery click sets wallpaper", store.currentURL?.path == target)

    _ = js("__tap('[data-tab=\"wallpaper\"]')")
    // offsetTop 只反映布局、不受入场动画 transform 影响
    let top0 = js("document.getElementById('tabbody').offsetTop")
    let changes0 = store.changesToday
    _ = js("__tap('#btnRun')")
    spin(0.4)
    check("pause freezes countdown", !store.isRunning && store.armed && store.remaining > 0)
    let top1 = js("document.getElementById('tabbody').offsetTop")
    _ = js("__tap('#btnRun')")
    spin(0.4)
    check("resume no immediate wallpaper change", store.isRunning && store.changesToday == changes0)
    let top2 = js("document.getElementById('tabbody').offsetTop")
    check("no layout jump on pause/resume", top0 == top1 && top1 == top2)

    _ = js("__tap('[data-tab=\"settings\"]')")
    spin(0.3)
    let allBefore = store.settings.allScreens
    _ = js("__tap('input[data-toggle=\"allScreens\"]')")
    spin(0.4)
    check("toggle flips setting", store.settings.allScreens == !allBefore)
    _ = js("__tap('input[data-toggle=\"allScreens\"]')")
    spin(0.3)
    // 真实用户点的是开关轨道（label/i），不是隐藏 input
    let trackBefore = store.settings.allScreens
    _ = js("__tap('[data-switch=\"allScreens\"] i')")
    spin(0.4)
    check("switch track click flips setting", store.settings.allScreens == !trackBefore)
    _ = js("__tap('[data-switch=\"allScreens\"] i')")
    spin(0.3)

    _ = js("__tap('[data-tab=\"settings\"]')")
    spin(0.3)
    _ = js("__tap('[data-preset=\"5|minutes\"]')")
    spin(0.4)
    check("preset chip sets interval", store.settings.intervalValue == 5 && store.settings.intervalUnit == .minutes)

    _ = js("__tap('[data-step=\"1\"]')")
    spin(0.4)
    check("stepper increments interval", store.settings.intervalValue == 6)

    _ = js("__tap('[data-tab=\"library\"]')")
    spin(0.3)
    let blBefore = store.settings.blacklist.count
    _ = js("""
      const cell = document.querySelector('#tabbody [data-ctx]');
      cell.dispatchEvent(new MouseEvent('contextmenu', {bubbles:true, clientX:120, clientY:220}));
      'ok'
    """)
    spin(0.3)
    check("context menu opens", js("document.getElementById('ctx').style.display") == "block")
    let menuTarget = js("document.querySelector('#ctx [data-cmd=\"blacklistPath\"]').dataset.arg")
    let tapResult = js("__tap('#ctx [data-cmd=\"blacklistPath\"]')")
    let end = Date().addingTimeInterval(4)
    while Date() < end && (store.settings.blacklist.count == blBefore || store.isScanning) { spin(0.05) }
    let blocked = menuTarget == target && tapResult == "ok" && !store.isScanning
        && store.settings.blacklist.count == blBefore + 1 && store.settings.blacklist.contains(target)
        && !store.images.contains { $0.path == target }
    check("context blacklist works", blocked)
    if !blocked {
        print("target=\(target) menuTarget=\(menuTarget) tap=\(tapResult) previousCount=\(blBefore)")
        store.printTestPaths()
    }
    // 内置源优先，首格可能就是后续每日入库断言所用的样图。
    _ = js("__tap('#blocked [data-cmd=\"unblacklist\"]')")
    let restoreEnd = Date().addingTimeInterval(4)
    while Date() < restoreEnd && (store.settings.blacklist.contains(target) || store.isScanning) { spin(0.05) }
    check("unblacklist restores gallery", store.settings.blacklist.count == blBefore && store.images.contains { $0.path == target })

    _ = js("__tap('[data-cmd=\"rescan\"]')")
    spin(0.8)
    check("rescan keeps library", store.images.count >= 8)

    _ = js("__tap('[data-tab=\"settings\"]')")
    spin(0.3)
    let runningBeforeDaily = store.isRunning
    _ = js("__tap('[data-switch=\"dailyMode\"] i')")
    spin(0.8)
    check("daily mode suspends rotation", store.settings.dailyMode && !store.isRunning)
    check("daily provider applied", store.dailyInfo != nil && store.currentURL?.path == store.dailyInfo?.path)
    check("daily image in gallery", store.images.contains(where: { $0.path == store.dailyInfo?.path }))
    _ = js("__tap('[data-tab=\"wallpaper\"]')")
    spin(0.3)
    check("daily UI renders", jsTrue("document.getElementById('tabbody').innerHTML.includes('Bing 每日')"))
    // 轨道再点一次 = 关闭（验证不会自己弹回）
    _ = js("__tap('[data-tab=\"settings\"]')")
    spin(0.3)
    _ = js("__tap('[data-switch=\"dailyMode\"] i')")
    spin(0.6)
    check("daily track toggle off sticks", !store.settings.dailyMode)
    _ = js("__tap('[data-switch=\"dailyMode\"] i')")
    spin(0.8)
    check("daily track toggle on sticks", store.settings.dailyMode)
    _ = js("__tap('[data-tab=\"wallpaper\"]')")
    spin(0.3)
    _ = js("__tap('[data-daily-off]')")
    spin(0.5)
    check("exit daily restores rotation", !store.settings.dailyMode && store.isRunning == runningBeforeDaily)
    check("no JS runtime errors", js("window.__err") == "")
    win.orderOut(nil)
    print(pass ? "INTERACTION PASS" : "INTERACTION FAIL")
}