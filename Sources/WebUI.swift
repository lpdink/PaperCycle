import AppKit
import WebKit

/// magpie 式渲染壳：原生 AppKit 托盘/窗口 + 系统 WKWebView 渲染 Web UI。
/// JS → Swift 走 WKScriptMessageHandler；Swift → JS 推状态；缩略图走自定义 pcimg:// scheme。
final class WebPanelController: NSViewController, WKScriptMessageHandler, WKURLSchemeHandler, WKNavigationDelegate {
    let store: Store
    let mode: String
    var openWindow: () -> Void = {}
    private(set) var webView: WKWebView!
    private var ready = false
    var onReady: (() -> Void)?
    private var liveTasks = Set<ObjectIdentifier>()
    private let taskLock = NSLock()

    init(store: Store, mode: String) {
        self.store = store
        self.mode = mode
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "pc")
        config.setURLSchemeHandler(self, forURLScheme: "pcimg")
        config.preferences.setValue(true, forKey: "developerExtrasEnabled")
        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: mode == "popover" ? 380 : 980,
                                         height: mode == "popover" ? 620 : 700),
                           configuration: config)
        wv.navigationDelegate = self
        wv.autoresizingMask = [.width, .height]
        wv.setValue(false, forKey: "drawsBackground")
        wv.underPageBackgroundColor = NSColor(hex: 0x0A0F1E)
        webView = wv
        view = wv
        loadUI()
    }

    private func uiURL() -> URL? {
        if let bundled = Bundle.main.url(forResource: "ui", withExtension: "html") { return bundled }
        // 开发态：源码目录
        let dev = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/ui.html")
        return FileManager.default.fileExists(atPath: dev.path) ? dev : nil
    }

    func loadUI() {
        guard let url = uiURL() else { return }
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = true
        pushState()
        onReady?()
    }

    // MARK: 状态推送

    func pushState() {
        guard ready, let webView else { return }
        let state = store.webState(mode: mode)
        guard let data = try? JSONSerialization.data(withJSONObject: state),
              var json = String(data: data, encoding: .utf8) else { return }
        json = json.replacingOccurrences(of: "\u{2028}", with: "\\u2028")
                   .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        webView.evaluateJavaScript("window.__pcState && window.__pcState(\(json));", completionHandler: nil)
    }

    // MARK: JS → Swift

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let cmd = body["cmd"] as? String else { return }
        let arg = body["arg"]
        switch cmd {
        case "next": store.advance(manual: true)
        case "toggleRun": store.toggleRunning()
        case "prev": store.previous()
        case "set":
            if let p = arg as? String { store.setWallpaper(to: URL(fileURLWithPath: p)) }
        case "blacklist": store.blacklistCurrent()
        case "blacklistPath":
            if let p = arg as? String { store.mutateBlacklistAdd(p) }
        case "unblacklist":
            if let p = arg as? String { store.removeFromBlacklist(p) }
        case "reveal":
            if let p = arg as? String { store.revealInFinder(URL(fileURLWithPath: p)) }
        case "addFolder": pickFolders()
        case "removeFolder":
            if let id = arg as? String, let uuid = UUID(uuidString: id) { store.removeFolder(uuid) }
        case "folderEnabled":
            if let d = arg as? [String: Any], let id = d["id"] as? String,
               let uuid = UUID(uuidString: id), let on = d["on"] as? Bool {
                store.setFolderEnabled(uuid, on)
            }
        case "rescan": store.rescan()
        case "openWindow": openWindow()
        case "quit": NSApp.terminate(nil)
        case "dismissError": store.dismissError()
        case "dailyMode":
            if let on = arg as? Bool { store.setDailyMode(on) }
        case "dailyFetchNow": store.refreshDaily(apply: true)
        case "dailySet":
            if let p = arg as? String { store.showDailyHistory(p) }
        case "dailyReveal": NSWorkspace.shared.open(store.dailyCacheDir)
        case "launchAtLogin":
            if let on = arg as? Bool { store.setLaunchAtLogin(on) }
        case "setting":
            if let d = arg as? [String: Any], let key = d["key"] as? String {
                applySetting(key: key, value: d["value"])
            }
        default: break
        }
        if let notify = store.tickHandler { notify() } else { pushState() }
    }

    private func applySetting(key: String, value: Any?) {
        switch key {
        case "intervalValue":
            if let v = value as? Double { store.settings.intervalValue = max(1, min(999, v)) }
            else if let v = value as? Int { store.settings.intervalValue = Double(max(1, min(999, v))) }
        case "intervalUnit":
            if let v = value as? String, let u = IntervalUnit(rawValue: v) { store.settings.intervalUnit = u }
        case "order":
            if let v = value as? String, let o = PlayOrder(rawValue: v) { store.settings.order = o }
        case "fillMode":
            if let v = value as? String, let m = FillMode(rawValue: v) { store.settings.fillMode = m }
        case "fillColorHex":
            if let v = value as? Int, (0...0xFFFFFF).contains(v) { store.settings.fillColorHex = UInt32(v) }
        case "minResolution":
            if let v = value as? String, let r = MinResolution(rawValue: v) { store.settings.minResolution = r }
        case "allScreens": if let v = value as? Bool { store.settings.allScreens = v }
        case "startOnLaunch": if let v = value as? Bool { store.settings.startOnLaunch = v }
        case "changeOnStart": if let v = value as? Bool { store.settings.changeOnStart = v }
        case "showCountdown": if let v = value as? Bool { store.settings.showCountdown = v }
        case "pauseWhileMirroring": if let v = value as? Bool { store.settings.pauseWhileMirroring = v }
        case "dailyMarket": if let v = value as? String, BingClient.markets.contains(v) { store.settings.dailyMarket = v }
        case "dailyResolution": if let v = value as? String, BingClient.resolutions.contains(v) { store.settings.dailyResolution = v }
        default: break
        }
    }

    private func pickFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.message = "选择壁纸文件夹或图片文件"
        panel.prompt = "添加"
        if panel.runModal() == .OK { store.addFolders(panel.urls) }
    }

    // MARK: pcimg:// 缩略图

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        let id = ObjectIdentifier(urlSchemeTask)
        taskLock.lock(); liveTasks.insert(id); taskLock.unlock()
        guard let url = urlSchemeTask.request.url,
              let path = thumbnailPath(url) else {
            fail(urlSchemeTask); return
        }
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let size = Int(comps?.queryItems?.first(where: { $0.name == "s" })?.value ?? "240") ?? 240
        let fileURL = URL(fileURLWithPath: path)
        ThumbCache.shared.pngData(fileURL, size) { [weak self] data in
            guard let self else { return }
            self.taskLock.lock()
            let alive = self.liveTasks.contains(id)
            self.taskLock.unlock()
            guard alive else { return }
            guard let data else { self.fail(urlSchemeTask); return }
            let response = URLResponse(url: url, mimeType: "image/png",
                                       expectedContentLength: data.count, textEncodingName: nil)
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(data)
            urlSchemeTask.didFinish()
            self.taskLock.lock(); self.liveTasks.remove(id); self.taskLock.unlock()
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        taskLock.lock(); liveTasks.remove(ObjectIdentifier(urlSchemeTask)); taskLock.unlock()
    }

    private func fail(_ task: WKURLSchemeTask) {
        task.didFailWithError(NSError(domain: "pcimg", code: 404))
        taskLock.lock(); liveTasks.remove(ObjectIdentifier(task)); taskLock.unlock()
    }
}

// pcimg://thumb/ 后面是 encodeURIComponent 编码的完整绝对路径，只解码一次。
func thumbnailPath(_ url: URL) -> String? {
    guard let encoded = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath,
          let path = String(encoded.dropFirst()).removingPercentEncoding, path.hasPrefix("/") else { return nil }
    return path
}

extension Store {
    /// 两种 WebView 和离线回归使用相同的完整状态，不在每个时钟 tick 重读磁盘。
    func webState(mode: String) -> [String: Any] {
        let store = self
        let s = store.settings
        var folders: [[String: Any]] = []
        for f in s.folders {
            folders.append(["id": f.id.uuidString, "path": f.path,
                            "name": f.isBuiltin ? "Bing 每日壁纸" : f.displayName,
                            "enabled": f.enabled, "count": store.folderCounts[f.id] ?? 0,
                            "builtin": f.isBuiltin])
        }
        let images = store.images.map { ["p": $0.path, "n": $0.lastPathComponent] }
        return [
            "mode": mode,
            "running": store.isRunning,
            "armed": store.armed,
            "statusText": store.statusText,
            "remaining": store.remaining,
            "progress": store.progress,
            "intervalLabel": s.intervalLabel,
            "settings": [
                "intervalValue": s.intervalValue,
                "intervalUnit": s.intervalUnit.rawValue,
                "order": s.order.rawValue,
                "fillMode": s.fillMode.rawValue,
                "fillColorHex": s.fillColorHex,
                "minResolution": s.minResolution.rawValue,
                "allScreens": s.allScreens,
                "startOnLaunch": s.startOnLaunch,
                "changeOnStart": s.changeOnStart,
                "showCountdown": s.showCountdown,
                "pauseWhileMirroring": s.pauseWhileMirroring,
                "launchAtLogin": s.launchAtLogin,
                "dailyMarket": s.dailyMarket,
                "dailyResolution": s.dailyResolution
            ],
            "folders": folders,
            "images": images,
            "total": store.images.count,
            "current": store.currentURL?.path ?? "",
            "currentName": store.currentURL?.lastPathComponent ?? "",
            "currentDir": store.currentURL?.deletingLastPathComponent().lastPathComponent ?? "",
            "history": store.history.prefix(12).map { $0.path },
            "blacklist": s.blacklist,
            "scanning": store.isScanning,
            "error": store.lastError ?? store.scanError ?? "",
            "changesToday": store.changesToday,
            "canPrev": store.canGoPrevious,
            "dailyMode": s.dailyMode,
            "dailyFetching": store.dailyFetching,
            "dailyError": store.dailyError ?? "",
            "daily": store.dailyInfo.map { ["date": $0.date, "title": $0.title, "copyright": $0.copyright, "path": $0.path, "url": $0.sourceURL, "market": $0.market] } ?? [:],
            "dailyHistory": store.dailyHistory.map { ["date": $0.date, "path": $0.path, "title": $0.title] },
            "markets": BingClient.markets
        ]
    }
}
