import Foundation

/// 无 NSApplication、真实屏幕、登录项、用户偏好或网络。用真实目录和延迟回调覆盖异步竞态。
enum OfflineTest {
    static func run() -> Bool {
        var passed = true
        func check(_ name: String, _ ok: Bool) {
            print((ok ? "PASS " : "FAIL ") + name)
            if !ok { passed = false }
        }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.libraryURL.appendingPathComponent("pc-offline-\(UUID())", isDirectory: true)
        let cache = root.appendingPathComponent("BingDaily", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        // 1×1 RGB PNG，直接供 ImageIO 读取，无需 AppKit 绘图环境。
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP438AAAAQBAYDFKhhdAAAAAElFTkSuQmCC")!
        func fixture(_ day: Int, market: String = "zh-CN") throws -> DailyInfo {
            let date = String(format: "2026-01-%02d", day)
            let file = cache.appendingPathComponent("\(date)-\(market)-uhd.png")
            try png.write(to: file)
            let info = DailyInfo(date: date, title: "第 \(day) 张", copyright: "测试",
                                 path: file.path, sourceURL: "", market: market)
            try JSONEncoder().encode(info).write(to: file.deletingPathExtension().appendingPathExtension("json"))
            return info
        }
        do {
            try fm.createDirectory(at: cache, withIntermediateDirectories: true)
            try checkAliases(root: root, png: png, check: check)
            try checkCache(root: root, check: check)
            try checkTiming(root: root, png: png, check: check)
            let store = Store(autostart: false, cacheDir: cache, offline: true)
            var writes: [String] = []
            var canApply = true
            store.overrideWallpaperWrite { url in
                guard canApply else { return false }
                writes.append(url.path)
                return true
            }
            var commits = 0
            store.tickHandler = { [weak store] in if store?.isScanning == false { commits += 1 } }
            var result = try fixture(1)
            store.dailyProvider = { _, _, _, done in done(result, nil) }
            store.refreshDaily(apply: true)
            let beforeCommit = commits
            let published = settled(store) && commits > beforeCommit
                && !store.settings.dailyMode && store.nextDailyChange == nil && writes == [result.path]
                && store.history.map { $0.path } == writes && store.images.map { $0.path } == writes
                && store.dailyInfo == result && store.dailyHistory == [result] && store.currentURL?.path == result.path
            check("manual fetch off applies and publishes first scan", published)
            if !published {
                print("expected=\(result.path) writes=\(writes) commits=\(beforeCommit)->\(commits) nextDaily=\(String(describing: store.nextDailyChange))")
                store.printTestPaths()
            }
            guard let builtin = store.settings.folders.first(where: { $0.isBuiltin }) else {
                print("FAIL missing built-in source")
                return false
            }
            let first = store.webState(mode: "popover")
            check("first item reaches both history lists", (first["history"] as? [String]) == writes
                  && (first["dailyHistory"] as? [[String: String]])?.first?["path"] == result.path)
            let original = result
            result = try fixture(2)
            store.refreshDaily(apply: true)
            check("new file visible before background scan", store.images.contains { $0.path == result.path }
                  && store.folderCounts[builtin.id] == 2 && store.dailyHistory.first == result)
            check("existing source refreshes without mode switch", settled(store) && store.folderCounts[builtin.id] == 2
                  && store.images.count == 2 && store.dailyHistory == [result, original]
                  && store.history.first?.path == result.path && store.changesToday == 2)
            store.refreshDaily(apply: false)
            check("cache hit deduplicates without application", settled(store) && writes.count == 2
                  && store.dailyHistory.count == 2 && store.settings.folders.count == 1)

            canApply = false
            result = try fixture(3)
            store.refreshDaily(apply: true)
            check("application failure still indexes download", settled(store) && store.dailyInfo == result
                  && store.dailyHistory.first == result && store.images.count == 3 && store.dailyError != nil
                  && store.currentURL?.path == writes.last && store.history.count == 2 && store.changesToday == 2)
            canApply = true
            store.showDailyHistory(result.path)
            check("manual retry clears application error", store.dailyError == nil && store.changesToday == 3
                  && store.currentURL?.path == result.path)
            store.addFolders([root])
            store.setFolderEnabled(builtin.id, false)
            result = try fixture(4)
            store.refreshDaily(apply: true)
            check("disabled source excluded even under enabled parent", settled(store) && store.images.isEmpty
                  && store.currentURL?.path == result.path && store.dailyHistory.count == 4 && store.dailyError == nil)
            store.setFolderEnabled(builtin.id, true)
            store.mutateBlacklistAdd(original.path)
            check("blacklist updates count and pool", settled(store) && store.folderCounts[builtin.id] == 3
                  && !store.images.contains { $0.path == original.path })
            store.settings.minResolution = .hd
            store.removeFromBlacklist(original.path)
            check("resolution excludes pool only", settled(store) && store.images.isEmpty && store.dailyHistory.count == 4)
            store.settings.minResolution = .none
            store.settings.order = .sequential
            store.start()
            store.rescan()
            store.rescan()
            check("superseding scans bootstrap exactly once", settled(store) && store.isRunning
                  && store.nextChange != nil && writes.count == 5 && store.images.count == 4)
            store.pause()
            let frozen = store.pausedRemaining
            var replies: [(DailyInfo?, Error?) -> Void] = []
            var requests: [String] = []
            store.dailyProvider = { market, resolution, _, done in
                requests.append(market + "/" + resolution)
                replies.append(done)
            }
            store.setDailyMode(true)
            store.toggleRunning()
            store.settings.dailyMarket = "en-US"
            store.settings.dailyResolution = "1080"
            guard requests == ["zh-CN/uhd", "en-US/uhd", "en-US/1080"] else {
                print("FAIL market/resolution did not supersede request")
                return false
            }
            let superseded = try fixture(5)
            replies[0](superseded, nil)
            check("stale success cannot finish active request", store.dailyFetching && !store.isRunning
                  && store.dailyInfo == result && writes.count == 5)
            let selected = try fixture(6, market: "en-US")
            replies[2](selected, nil)
            replies[1](nil, URLError(.timedOut))
            check("latest request owns preview, application and schedule", settled(store) && writes.count == 6
                  && store.images.count == 6 && store.dailyInfo == selected && !store.dailyFetching
                  && store.dailyError == nil && store.nextDailyChange != nil && writes.last == selected.path)
            store.refreshDaily(apply: true)
            store.setDailyMode(false)
            guard replies.count == 4 else { print("FAIL missing refresh"); return false }
            replies[3](try fixture(7, market: "en-US"), nil)
            check("late completion after exit only updates cache", settled(store) && store.images.count == 7
                  && store.dailyHistory.count == 7 && store.dailyInfo == selected && store.nextDailyChange == nil
                  && !store.isRunning && !store.dailyFetching && store.pausedRemaining == frozen && frozen != nil && writes.count == 6)
            store.refreshDaily(apply: true)
            store.setWallpaper(to: URL(fileURLWithPath: original.path))
            guard replies.count == 5 else { print("FAIL missing manual request"); return false }
            replies[4](selected, nil)
            check("manual selection wins against delayed manual fetch", settled(store) && !store.dailyFetching
                  && store.history.first?.path == original.path && writes.last == original.path && writes.count == 7)
            store.resume()
            store.dailyProvider = { _, _, _, done in done(nil, URLError(.timedOut)) }
            store.setDailyMode(true)
            check("automatic failure schedules retry", store.dailyError != nil
                  && abs((store.nextDailyChange?.timeIntervalSinceNow ?? 0) - 1800) < 3)
            store.setDailyMode(false)
            store.refreshDaily(apply: true)
            check("manual failure leaves rotation and previous image intact", store.isRunning && store.nextChange != nil
                  && store.dailyError != nil && store.nextDailyChange == nil && store.currentURL?.path == original.path)
            store.pause()
            // 模拟无屏取图、双屏恢复和退出模式后的旧重试。
            store.dailyProvider = { _, _, _, done in done(selected, nil) }
            store.wallpaperDisplays = { [] }
            let beforeRetry = store.changesToday
            store.setDailyMode(true)
            check("no displays defers application", store.dailyError != nil && store.changesToday == beforeRetry)
            var screens: [URL?] = [nil, nil]
            let connected = {
                (0..<2).map { i in
                    Store.WallpaperDisplay(imageURL: { screens[i] }, setImage: { url, _ in screens[i] = url; return true })
                }
            }
            store.wallpaperDisplays = connected
            store.syncWallpaper()
            screens[1] = nil
            store.syncWallpaper()
            check("display catch-up counts once", screens.allSatisfy { $0?.path == selected.path }
                  && store.dailyError == nil && store.changesToday == beforeRetry + 1)
            store.wallpaperDisplays = { [] }
            store.dailyProvider = { _, _, _, done in done(original, nil) }
            store.refreshDaily(apply: true)
            store.setDailyMode(false)
            store.wallpaperDisplays = connected
            store.syncWallpaper()
            check("exit cancels pending display retry", settled(store) && screens.allSatisfy { $0?.path == selected.path }
                  && store.currentURL?.path == selected.path && store.changesToday == beforeRetry + 1)
            for day in 8...12 { _ = try fixture(day) }
            for i in 1...400 { try png.write(to: cache.appendingPathComponent("extra-\(i).png")) }
            let loaded = Store(autostart: true, cacheDir: cache, offline: true)
            loaded.settings.order = .sequential
            var launches = 0
            loaded.overrideWallpaperWrite { _ in launches += 1; return true }
            loaded.rescan()
            check("cached launch runs once", settled(loaded) && launches == 1 && loaded.nextChange != nil)
            loaded.pause()
            loaded.settings.dailyMarket = "ja-JP"
            loaded.settings.dailyResolution = "screen"
            for mode in ["window", "popover"] {
                let state = loaded.webState(mode: mode)
                let settings = state["settings"] as? [String: Any]
                let history = state["dailyHistory"] as? [[String: String]]
                check("\(mode) full JSON state", JSONSerialization.isValidJSONObject(state)
                      && (state["images"] as? [[String: String]])?.count == 412 && state["total"] as? Int == 412
                      && settings?["dailyMarket"] as? String == "ja-JP" && settings?["dailyResolution"] as? String == "screen"
                      && history?.count == 12 && history?.first?["date"] == "2026-01-12" && history?.last?["date"] == original.date)
            }
            try fm.removeItem(atPath: original.path)
            loaded.rescan()
            check("missing cached file pruned on rescan", settled(loaded) && loaded.dailyHistory.count == 11
                  && loaded.images.count == 411 && !loaded.history.contains { $0.path == original.path })
            let encoded = URL(string: "pcimg://thumb/%2Ftmp%2F100%25%20%252F.png?s=240")!
            check("thumbnail path decoded once", thumbnailPath(encoded) == "/tmp/100% %2F.png")
        } catch {
            print("FAIL offline fixtures: \(error)")
            passed = false
        }
        print(passed ? "OFFLINE TEST PASS" : "OFFLINE TEST FAIL")
        return passed
    }

    // 等自然异步提交，不能在这里调用 rescanSync 掩盖漏扫。
    private static func settled(_ store: Store) -> Bool {
        let end = Date().addingTimeInterval(8)
        while store.isScanning && Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        return !store.isScanning
    }

    private static func checkAliases(root: URL, png: Data, check: (String, Bool) -> Void) throws {
        let fm = FileManager.default
        let dir = root.appendingPathComponent("original", isDirectory: true)
        let link = root.appendingPathComponent("alias", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: dir)
        defer { try? fm.removeItem(at: link); try? fm.removeItem(at: dir) }
        let file = dir.appendingPathComponent("photo.png")
        let alias = link.appendingPathComponent(file.lastPathComponent)
        try png.write(to: file)
        #if os(macOS)
        check("macOS private and public var aliases", URL(fileURLWithPath: "/private/var").libraryURL.path == URL(fileURLWithPath: "/var").libraryURL.path)
        #endif
        let store = Store(autostart: false, cacheDir: link, offline: true)
        let info = DailyInfo(date: "2026-01-01", title: "link", copyright: "", path: alias.path, sourceURL: "", market: "zh-CN")
        try JSONEncoder().encode(info).write(to: dir.appendingPathComponent("photo.json"))
        store.dailyProvider = { _, _, _, done in done(info, nil) }
        store.overrideWallpaperWrite { $0.path == file.path }
        store.refreshDaily(apply: true)
        store.addFolders([dir, link])
        let loaded = Store(autostart: false, cacheDir: dir, offline: true)
        let scanned = settled(store) && settled(loaded)
        let state = store.webState(mode: "window")
        let synced = scanned && alias.path != file.path && store.settings.folders.count == 1
            && (state["images"] as? [[String: String]])?.first?["p"] == file.path
            && (state["daily"] as? [String: String])?["path"] == file.path
            && (state["history"] as? [String]) == [file.path]
            && store.images.map { $0.path } == [file.path] && store.currentURL?.path == file.path
            && store.history.map { $0.path } == [file.path] && store.dailyInfo?.path == file.path
            && store.dailyHistory.map { $0.path } == [file.path] && loaded.dailyHistory == store.dailyHistory
            && loaded.images.map { $0.path } == [file.path]
        check("alias fetch, gallery, application, archive and restart agree exactly", synced)
        store.mutateBlacklistAdd(alias.path)
        let excluded = settled(store) && store.settings.blacklist == [file.path] && store.images.isEmpty
            && store.currentURL?.path == file.path && store.history.count == 1 && store.dailyHistory.count == 1
        check("alias blacklist removes only rotation candidate", excluded)
        if !synced || !excluded {
            print("original=\(file.path) alias=\(alias.path)")
            store.printTestPaths()
            loaded.printTestPaths()
        }
        store.removeFromBlacklist(file.path)
        check("canonical path restores alias", settled(store) && store.settings.blacklist.isEmpty && store.images.map { $0.path } == [file.path])
        store.setDailyMode(true)
        let count = store.changesToday
        store.blacklistCurrent()
        check("daily blacklist keeps applied image", settled(store) && store.images.isEmpty && store.lastError == nil
              && store.currentURL?.path == file.path && store.changesToday == count)
    }

    private static func checkCache(root: URL, check: (String, Bool) -> Void) throws {
        let fm = FileManager.default
        let dir = root.appendingPathComponent("versions", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        // 两张不同颜色的 2×2 JPEG。
        let red = Data(base64Encoded: "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAACAAIDASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAb/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFQEBAQAAAAAAAAAAAAAAAAAABgf/xAAUEQEAAAAAAAAAAAAAAAAAAAAA/9oADAMBAAIRAxEAPwCLAGVxf//Z")!
        let blue = Data(base64Encoded: "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAACAAIDASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAf/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFQEBAQAAAAAAAAAAAAAAAAAABQf/xAAUEQEAAAAAAAAAAAAAAAAAAAAA/9oADAMBAAIRAxEAPwCOALiMf//Z")!
        let base = dir.appendingPathComponent("2026-01-01-zh-CN-uhd.jpg", isDirectory: false)
        let sidecar = base.deletingPathExtension().appendingPathExtension("json")
        let first = DailyInfo(date: "2026-01-01", title: "red", copyright: "", path: base.path,
                              sourceURL: "https://example.org/red.jpg", market: "zh-CN")
        let store = Store(autostart: false, cacheDir: dir, offline: true)
        store.overrideWallpaperWrite { $0.path == base.path }
        var request = first
        var data = red
        store.dailyProvider = { _, _, _, done in
            do { done(try BingClient.cachedOrStore(request, jpeg: data), nil) }
            catch { done(nil, error) }
        }
        for blocked in [sidecar, base] {
            try fm.createDirectory(at: blocked, withIntermediateDirectories: false)
            store.refreshDaily(apply: true)
            check("failed first \(blocked.pathExtension) commit publishes nothing", settled(store) && store.dailyError != nil
                  && store.images.isEmpty && store.dailyHistory.isEmpty && store.currentURL == nil
                  && BingClient.cachedInfos(in: dir).isEmpty && (try? fm.contentsOfDirectory(atPath: dir.path)) == [blocked.lastPathComponent])
            try fm.removeItem(at: blocked)
        }
        store.refreshDaily(apply: true)
        check("first commit uses original name", settled(store) && store.dailyHistory == [first]
              && store.currentURL?.path == first.path && store.images.count == 1 && store.dailyError == nil)
        request.title = "blue"
        request.sourceURL = "https://example.org/blue.jpg"
        data = blue
        let blocked = dir.appendingPathComponent("2026-01-01-zh-CN-uhd-2.json")
        try fm.createDirectory(at: blocked, withIntermediateDirectories: false)
        store.refreshDaily(apply: true)
        store.rescan()
        let restarted = Store(autostart: false, cacheDir: dir, offline: true)
        check("failed second sidecar preserves pair through rescan and restart", settled(store) && settled(restarted)
              && store.dailyError != nil && store.dailyHistory == [first] && restarted.dailyHistory == [first]
              && store.images.map { $0.path } == [first.path] && restarted.images.map { $0.path } == [first.path]
              && (try? Data(contentsOf: base)) == red)
        try fm.removeItem(at: blocked)
        store.refreshDaily(apply: true)
        guard let second = store.dailyInfo, second.path != first.path else {
            check("changed source has a distinct path", false)
            return
        }
        check("failed second application preserves old bytes and current", settled(store) && store.dailyError != nil
              && store.dailyHistory == [second, first] && store.currentURL?.path == first.path
              && store.history.map { $0.path } == [first.path] && store.changesToday == 1
              && (try? Data(contentsOf: base)) == red && (try? Data(contentsOf: URL(fileURLWithPath: second.path))) == blue)
        store.setWallpaper(to: base)
        check("unrelated success preserves Bing application error", store.dailyError != nil && store.currentURL?.path == first.path)
        let hit = try BingClient.cachedOrStore(request)
        let old = try BingClient.cachedOrStore(first)
        store.overrideWallpaperWrite { _ in true }
        store.refreshDaily(apply: true)
        let loaded = Store(autostart: false, cacheDir: dir, offline: true)
        let paths = Set([first.path, second.path])
        check("both versions reused and indexed exactly once", settled(store) && settled(loaded) && hit == second && old == first
              && store.currentURL?.path == second.path && store.dailyError == nil && store.dailyHistory.count == 2
              && Set(loaded.dailyHistory.map { $0.path }) == paths && Set(loaded.images.map { $0.path }) == paths)
    }

    private static func checkTiming(root: URL, png: Data, check: (String, Bool) -> Void) throws {
        let dir = root.appendingPathComponent("timing", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = ["A.png", "B.png", "C.png"].map { dir.appendingPathComponent($0) }
        for file in files { try png.write(to: file) }
        let store = Store(autostart: false, cacheDir: dir, offline: true)
        let midnight = BingClient.nextMidnight(after: Date(timeIntervalSince1970: 1_770_000_000))
        var time = midnight.addingTimeInterval(-600)
        store.clock = { time }
        store.settings.order = .sequential
        store.settings.intervalUnit = .seconds
        store.addFolders([dir])
        var attempts: [String] = []
        store.overrideWallpaperWrite { url in
            attempts.append(url.lastPathComponent)
            return url.lastPathComponent != "B.png"
        }
        store.start()
        check("sequential starts at A", settled(store) && attempts == ["A.png"])
        time.addTimeInterval(store.settings.intervalSeconds)
        store.tick()
        check("rejected B preserves A and schedules retry", store.lastError != nil && store.currentURL?.path == files[0].path
              && store.changesToday == 1 && store.history.count == 1 && store.remaining == store.settings.intervalSeconds)
        store.tick()
        time.addTimeInterval(store.settings.intervalSeconds)
        store.tick()
        check("next interval advances past rejected item", attempts == ["A.png", "B.png", "C.png"]
              && store.currentURL?.path == files[2].path && store.changesToday == 2 && store.lastError == nil)
        store.pause()
        var replies: [(DailyInfo?, Error?) -> Void] = []
        store.dailyProvider = { _, _, _, done in replies.append(done) }
        let prior = DailyInfo(date: "2025-12-01", title: "prior", copyright: "", path: files[0].path, sourceURL: "", market: "en-US")
        var fresh = prior
        fresh.path = files[2].path
        fresh.title = "fresh"
        // 取图回调先于唤醒通知。市场的图片日期可与本地日期不同。
        store.setDailyMode(true)
        time = midnight.addingTimeInterval(60)
        replies.first?(prior, nil)
        guard replies.count == 2 else { check("cross-day completion triggers refetch", false); return }
        check("cross-day completion only indexes old download", store.dailyHistory == [prior] && store.dailyInfo == nil
              && store.dailyFetching && attempts.count == 3 && store.nextDailyChange == nil)
        replies[1](fresh, nil)
        store.tick()
        check("market date cannot cause loop", replies.count == 2 && attempts.count == 4 && store.dailyInfo == fresh
              && store.nextDailyChange == BingClient.nextMidnight(after: time))
        // 唤醒先于旧请求返回，跨过多个本地午夜。
        store.refreshDaily(apply: true)
        time.addTimeInterval(3 * 86400)
        store.tick()
        store.tick()
        guard replies.count == 4 else { check("wake starts exactly one refetch", false); return }
        replies[2](prior, nil)
        check("wake ignores stale reply", store.dailyFetching && store.dailyInfo == fresh && attempts.count == 4)
        replies[3](fresh, nil)
        check("wake schedules from new local day", settled(store) && attempts.count == 5 && !store.dailyFetching
              && store.nextDailyChange == BingClient.nextMidnight(after: time) && store.changesToday == 1)
    }
}
