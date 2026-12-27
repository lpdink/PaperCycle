import AppKit
import WebKit

/// 菜单栏入口：NSStatusItem + magpie 式锚定 NSPanel（非 NSPopover，避免自动重锚/尺寸动画抖动）
/// + 独立设置窗口。渲染均为 WKWebView。
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = Store()
    var statusItem: NSStatusItem!
    var trayPanel: NSPanel!
    var popoverPanel: WebPanelController!
    var windowPanel: WebPanelController?
    var window: NSWindow?
    private weak var activeMenu: NSMenu?
    private var updateQueued = false
    private var flashWork: DispatchWorkItem?
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var localKeyMonitor: Any?

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)   // 无 Dock 图标，纯菜单栏
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "photo.on.rectangle.angled",
                                   accessibilityDescription: "PaperCycle")
            button.image?.isTemplate = true
            button.target = self
            button.action = #selector(statusClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "PaperCycle · 壁纸轮换"
        }
        popoverPanel = WebPanelController(store: store, mode: "popover")
        popoverPanel.openWindow = { [weak self] in self?.showWindow() }
        buildTrayPanel()
        installMonitors()

        store.tickHandler = { [weak self] in
            // 同一轮事件中的扫描、取图和写屏只推一次最终快照。
            guard let self, !self.updateQueued else { return }
            self.updateQueued = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.updateQueued = false
                self.updateTitle()
                if let menu = self.activeMenu { self.updateMenu(menu) }
                if self.trayPanel.isVisible { self.popoverPanel.pushState() }
                if self.window?.isVisible == true { self.windowPanel?.pushState() }
            }
        }
        store.changeHandler = { [weak self] in self?.flashIcon() }

        let smoke = ProcessInfo.processInfo.environment["PAPER_CYCLE_SMOKE"] != nil
        let diag = ProcessInfo.processInfo.environment["PAPER_CYCLE_DIAG"] != nil
        if diag {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("papercycle-diag-\(UUID().uuidString)")
            _ = DemoArt.makeLibrary(in: tmp)
            store.addFolders([tmp])
            store.start()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: { [weak self] in
                guard let self else { return }
                self.togglePopover()
                var n = 0
                var origins = Set<String>()
                Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { t in
                    n += 1
                    origins.insert(NSStringFromPoint(self.trayPanel.frame.origin))
                    if n >= 240 {
                        t.invalidate()
                        NSLog("DIAG frames=240 distinctOrigins=%d size=%@ visible=%d",
                              origins.count, NSStringFromSize(self.trayPanel.frame.size),
                              self.trayPanel.isVisible ? 1 : 0)
                        NSApp.terminate(nil)
                    }
                }
            })
        } else if smoke {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                guard let self else { return }
                self.togglePopover()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    self.trayPanel.orderOut(nil)
                    self.showWindow()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        NSLog("SMOKE OK statusItem=\(self.statusItem != nil) window=\(self.window != nil) images=\(self.store.images.count) running=\(self.store.isRunning)")
                        NSApp.terminate(nil)
                    }
                }
            }
        } else if store.settings.folders.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.showWindow() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    // MARK: 托盘面板（magpie 式：固定尺寸锚定面板，首次点击即生效）

    private func buildTrayPanel() {
        let size = NSSize(width: 380, height: 620)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.becomesKeyOnlyIfNeeded = true
        let content = popoverPanel.view
        content.wantsLayer = true
        content.layer?.cornerRadius = 14
        content.layer?.masksToBounds = true
        content.frame = NSRect(origin: .zero, size: size)
        content.autoresizingMask = [.width, .height]
        panel.contentView = content
        trayPanel = panel
    }

    private func installMonitors() {
        // 点击面板之外（其它 App）→ 收起
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.trayPanel.orderOut(nil)
        }
        // 本 App 其它窗口点击 / Esc → 收起
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self else { return event }
            if self.trayPanel.isVisible, event.window !== self.trayPanel,
               event.window !== self.statusItem.button?.window {
                self.trayPanel.orderOut(nil)
            }
            return event
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { self?.trayPanel.orderOut(nil); return nil }
            return event
        }
    }

    private func positionTrayPanel() {
        guard let button = statusItem.button, let btnWindow = button.window else { return }
        let btnRectScreen = btnWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let size = trayPanel.frame.size
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(btnRectScreen.origin) }) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        var x = btnRectScreen.midX - size.width / 2
        x = max(visible.minX + 8, min(x, visible.maxX - size.width - 8))
        let y = visible.maxY - size.height - 6
        trayPanel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    @objc private func statusClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            trayPanel.orderOut(nil)
            let menu = buildMenu()
            if let button = statusItem.button {
                menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
            }
        } else {
            togglePopover()
        }
    }

    private func togglePopover() {
        if trayPanel.isVisible {
            trayPanel.orderOut(nil)
        } else {
            positionTrayPanel()
            trayPanel.makeKeyAndOrderFront(nil)   // 面板成为 key：WebView 首次点击即生效
            popoverPanel.pushState()
        }
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        let header = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
        menu.addItem(withTitle: "", action: #selector(nextNow), keyEquivalent: "").target = self
        menu.addItem(withTitle: "", action: #selector(toggleRun), keyEquivalent: "").target = self
        menu.addItem(withTitle: "打开设置窗口…", action: #selector(openWindow), keyEquivalent: "").target = self
        menu.addItem(withTitle: "重新扫描图库", action: #selector(rescan), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 PaperCycle", action: #selector(quit), keyEquivalent: "q").target = self
        activeMenu = menu
        updateMenu(menu)
        return menu
    }

    private func updateMenu(_ menu: NSMenu) {
        let daily = store.settings.dailyMode
        let countdown = store.armed ? " · " + formatRemaining(store.remaining) : ""
        menu.item(at: 0)?.title = "PaperCycle · " + store.statusText + countdown
        menu.item(at: 2)?.title = daily ? "立即取图应用" : "立即更换"
        menu.item(at: 3)?.title = daily ? "退出每日模式" : (store.isRunning ? "暂停轮换" : "开始轮换")
    }

    @objc private func nextNow() {
        if store.settings.dailyMode { store.refreshDaily(apply: true) }
        else { store.advance(manual: true) }
    }
    @objc private func toggleRun() {
        if store.settings.dailyMode { store.setDailyMode(false) }
        else { store.toggleRunning() }
    }
    @objc private func openWindow() { showWindow() }
    @objc private func rescan() { store.rescan() }
    @objc private func quit() { NSApp.terminate(nil) }

    private func updateTitle() {
        guard let button = statusItem.button else { return }
        let text: String
        if store.settings.showCountdown && (store.isRunning || store.settings.dailyMode) {
            text = " " + formatCountdownShort(store.remaining)
        } else {
            text = ""
        }
        // 仅在变化时写入，避免托盘按钮每 tick 重排
        if button.attributedTitle.string != text {
            if text.isEmpty {
                button.attributedTitle = NSAttributedString(string: "")
            } else {
                button.attributedTitle = NSAttributedString(string: text, attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                    .foregroundColor: NSColor.labelColor
                ])
            }
        }
    }

    private func flashIcon() {
        guard let button = statusItem.button else { return }
        flashWork?.cancel()
        button.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath",
                               accessibilityDescription: "已更换壁纸")
        button.image?.isTemplate = true
        let work = DispatchWorkItem { [weak button] in
            button?.image = NSImage(systemSymbolName: "photo.on.rectangle.angled",
                                    accessibilityDescription: "PaperCycle")
            button?.image?.isTemplate = true
        }
        flashWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    // MARK: 独立窗口

    func showWindow() {
        trayPanel.orderOut(nil)
        if window == nil {
            let panel = WebPanelController(store: store, mode: "window")
            panel.openWindow = {}
            windowPanel = panel
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 700),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
            w.title = "PaperCycle · 壁纸轮换"
            w.backgroundColor = NSColor(hex: 0x0A0F1E)
            w.isReleasedWhenClosed = false
            w.minSize = NSSize(width: 760, height: 560)
            w.contentView = panel.view
            w.center()
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        windowPanel?.pushState()
        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: - 入口

let args = CommandLine.arguments
if args.contains("--offline-test") {
    exit(OfflineTest.run() ? 0 : 1)
}
if args.contains("--selftest") {
    exit(SelfTest.run() ? 0 : 1)
}
if let i = args.firstIndex(of: "--render-previews"), i + 1 < args.count {
    renderPreviews(outDir: args[i + 1])
    exit(0)
}
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()