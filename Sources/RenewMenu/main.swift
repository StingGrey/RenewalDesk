import AppKit
import RenewCore
import ServiceManagement
import UserNotifications

// The login item links AppKit only. SwiftUI and the signing engine live in other processes.
@MainActor
final class MenuAgent: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private let menu = NSMenu()
    private var timer: Timer?
    private var budget: DispatchSourceTimer?
    private let prefs = UserDefaults.standard
    private var child: Process?
    private var lastAttempt = Date.distantPast
    private var manager: URL { tools.appendingPathComponent("RenewalDesk.app") }
    private var runner: URL { tools.appendingPathComponent("RenewWorker") }
    private var state: Library { (try? Library.read()) ?? Library() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(
            systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: "签名助手")
        item.button?.image?.isTemplate = true
        menu.delegate = self
        item.menu = menu
        if CommandLine.arguments.contains("--enable-login") { setLogin(true) }
        saveStatus()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(request(_:)),
            name: Notification.Name("com.btorn.RenewalDesk.preferences"), object: nil,
            suspensionBehavior: .deliverImmediately)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(wake),
            name: NSWorkspace.didWakeNotification, object: nil)
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timer?.tolerance = 20
        budget = limitMemory(40) { [weak self] in
            DispatchQueue.main.async {
                // Discard transient menu resources first. Restart the small agent only if continuously over budget.
                self?.menu.removeAllItems()
                URLCache.shared.removeAllCachedResponses()
                if megabytes() > 40 { self?.recycle() }
            }
        }
        tick()
        if CommandLine.arguments.contains("--show") || !prefs.bool(forKey: "hasOpened") {
            prefs.set(true, forKey: "hasOpened")
            openManager()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        openManager()
        return true
    }
    func saveStatus() {
        let login: String
        switch SMAppService.mainApp.status {
        case .enabled: login = "enabled"
        case .requiresApproval: login = "approval"
        case .notRegistered: login = "off"
        default: login = "unavailable"
        }
        try? write(
            ["login": login, "memory": String(format: "%.1f", megabytes()), "pid": String(getpid())],
            to: folder.appendingPathComponent("agent.json"))
    }
    func setLogin(_ enabled: Bool) {
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
            } else {
                try SMAppService.mainApp.unregister()
            }
            saveStatus()
        } catch {
            try? write(Job("登录项未更改，请检查系统设置中的登录项权限。", busy: false, failure: true), to: jobURL)
        }
    }
    @objc func request(_ note: Notification) {
        switch note.object as? String {
        case "loginOn": setLogin(true)
        case "loginOff": setLogin(false)
        case "notify": authorizeNotifications()
        default: break
        }
        saveStatus()
    }
    private func recycle() {
        guard child == nil else { return }
        if let d = prefs.object(forKey: "recycled") as? Date, Date().timeIntervalSince(d) < 1800 { return }
        prefs.set(Date(), forKey: "recycled")
        let launch = NSWorkspace.OpenConfiguration()
        launch.createsNewApplicationInstance = true
        launch.activates = false
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: launch) { app, _ in
            if app != nil { DispatchQueue.main.async { NSApp.terminate(nil) } }
        }
    }
    @objc func wake() { DispatchQueue.main.asyncAfter(deadline: .now() + 20) { self.tick() } }
    private func tick() {
        saveStatus()
        let library = state
        if library.needsCheck(Date()), Date().timeIntervalSince(lastAttempt) > 600, Job.current()?.busy != true {
            lastAttempt = Date()
            work(["scheduled"])
        }
        if library.auto,
            library.records.contains(where: { $0.enabled && $0.expiration.timeIntervalSinceNow < 86400 }),
            Date().timeIntervalSince(prefs.object(forKey: "alerted") as? Date ?? .distantPast) > 8 * 3600
        {
            let note = UNMutableNotificationContent()
            note.title = "请检查即将到期的签名"
            note.body = "将设备与 Mac 连接后，在签名助手中检查状态。"
            UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: "renewal", content: note, trigger: nil)
            ) { _ in }
            prefs.set(Date(), forKey: "alerted")
        }
        if library.auto,
            let waiting = library.records.first(where: {
                $0.enabled && $0.due(days: library.days) <= Date()
                    && library.bypass(for: $0.device)?.needsBypass == true
            }),
            Date().timeIntervalSince(prefs.object(forKey: "bypassAlerted") as? Date ?? .distantPast) > 8 * 3600
        {
            let note = UNMutableNotificationContent()
            note.title = "请先在 \(waiting.device.name) 执行 3 App Bypass"
            note.body = "本轮已续签 3 个应用，解锁手机点「隔空移除 xattr」或在手机运行 lara-f2 即可继续。"
            UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: "bypass", content: note, trigger: nil)
            ) { _ in }
            prefs.set(Date(), forKey: "bypassAlerted")
        }
        item.button?.toolTip = library.auto ? "签名助手 · 已管理 \(library.records.count) 个应用" : "签名助手 · 自动续签已暂停"
    }
    private func authorizeNotifications() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }
    private func work(_ args: [String]) {
        guard child == nil else { return }
        do {
            let task = try startWorker(runner, args)
            child = task
            task.terminationHandler = { [weak self] _ in
                DispatchQueue.main.async {
                    self?.child = nil
                    self?.saveStatus()
                }
            }
        } catch { try? write(Job("无法启动续签任务。", busy: false, failure: true), to: jobURL) }
    }
    @discardableResult
    private func row(_ text: String, _ action: Selector? = nil, _ symbol: String? = nil, _ key: String = "")
        -> NSMenuItem
    {
        let line = NSMenuItem(title: text, action: action, keyEquivalent: key)
        line.target = self
        if let symbol { line.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        menu.addItem(line)
        return line
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let library = state
        let job = Job.current()
        let busy = job?.busy == true
        let login = SMAppService.mainApp.status
        row("签名助手", #selector(openManager), "macwindow", "o")
        if busy {
            row(job?.label ?? "正在处理")
        } else if job?.failure == true {
            row("上次操作未完成 · 查看日志", #selector(openManager), "exclamationmark.triangle")
        }
        if !library.records.isEmpty {
            menu.addItem(.separator())
            var shown = Set<String>()
            for device in library.records.map(\.device) where shown.insert(device.udid).inserted {
                let bypass = library.bypass(for: device)
                let summary =
                    library.slotScans?[device.udid]?.summary(at: Date(), bypass: bypass)
                    ?? (bypass != nil ? "绕过模式 · 待扫描" : "待扫描")
                row("\(device.name) · 签名槽位 \(summary)", #selector(openManager), "square.grid.2x2")
                if bypass != nil && library.bypassTool(for: device) != nil {
                    let remote = row("隔空移除 \(device.name) 的 xattr", #selector(runRemoteBypass(_:)), "bolt.horizontal.circle")
                    remote.representedObject = device.id
                    remote.isEnabled = !busy
                }
                if bypass?.needsBypass == true {
                    let confirm = row("确认 \(device.name) 已完成 3 App Bypass", #selector(confirmBypass(_:)), "checkmark.shield")
                    confirm.representedObject = device.udid
                    confirm.isEnabled = !busy
                }
            }
            for entry in library.records.prefix(8) {
                let title = entry.name + "    " + entry.remaining()
                let line = row(title, #selector(openManager), "iphone")
                line.toolTip = entry.device.name + " · " + formatted(entry.expiration, year: true)
                let button = row("立即续签 " + entry.name, #selector(renew(_:)), "arrow.clockwise")
                button.representedObject = entry.id
                button.isEnabled = !busy
            }
            if library.auto { row("下次检查  " + formatted(library.nextTime())) }
        }
        menu.addItem(.separator())
        row("立即检查", #selector(check), "checkmark.circle", "r").isEnabled = !busy
        let toggle = row("自动续签", #selector(toggleAuto))
        toggle.state = library.auto ? .on : .off
        toggle.isEnabled = !busy
        let open = row(login == .requiresApproval ? "允许登录自启…" : "登录时启动", #selector(loginChanged))
        open.state = login == .enabled ? .on : .off
        row("管理应用与设置…", #selector(openManager), "slider.horizontal.3", ",")
        menu.addItem(.separator())
        row("退出签名助手", #selector(quit), nil, "q")
        saveStatus()
    }
    @objc func openManager() {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: manager, configuration: config) { _, error in
            if error != nil { DispatchQueue.main.async { NSAlert(error: error!).runModal() } }
        }
    }
    @objc private func renew(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { work(["renew", id]) }
    }
    @objc private func confirmBypass(_ sender: NSMenuItem) {
        if let udid = sender.representedObject as? String { work(["bypass-confirm", udid]) }
    }
    @objc private func runRemoteBypass(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { work(["bypass-run", id]) }
    }
    @objc private func check() { work(["check"]) }
    @objc private func toggleAuto() {
        let db = state
        work(["settings", db.auto ? "0" : "1", String(db.days), String(db.hours)])
    }
    @objc private func loginChanged() {
        if SMAppService.mainApp.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        } else {
            setLogin(SMAppService.mainApp.status != .enabled)
        }
    }
    @objc private func quit() { NSApp.terminate(nil) }
}

MainActor.assumeIsolated {
    let application = NSApplication.shared
    let delegate = MenuAgent()
    application.delegate = delegate
    application.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { application.run() }
}
