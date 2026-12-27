import AppKit
import RenewCore
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

enum Page: Hashable {
    case item(String)
    case history, settings, intro, discovery
}
struct Inbound: Identifiable {
    let id = UUID()
    let url: URL
}
@MainActor
final class Model: ObservableObject {
    @Published var db = Library()
    @Published var agent = [String: String]()
    @Published var job: Job?
    @Published var page: Page = .intro {
        didSet { if let entry { selectedDeviceUDID = entry.device.udid } }
    }
    @Published var selectedDeviceUDID: String?
    @Published var waiting = false
    // Keep the originating action distinct from jobs started by the menu agent.
    private(set) var operation: String?
    private(set) var target: String?
    @Published var titlebarInset: CGFloat = 36
    @Published var inbound: Inbound?
    @Published var issue: String?
    @Published var confirm: Record?
    @Published var now = Date()
    private var jobTimer: Timer?
    private var child: Process?
    var busy: Bool { waiting || job?.busy == true }
    var entry: Record? {
        if case .item(let id) = page { return db.records.first { $0.id == id } }
        return nil
    }
    var slotDevice: Device? {
        entry?.device ?? db.devices.first { $0.udid == selectedDeviceUDID }
            ?? db.records.first?.device ?? db.devices.first
    }
    var helper: URL {
        Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("RenewWorker")
    }
    func reload() {
        if let library = try? Library.read(), library != db {
            db = library
            switch page {
            case .item, .intro: if entry == nil { page = db.records.first.map { .item($0.id) } ?? .intro }
            default: break
            }
        }
        if let data = try? Data(contentsOf: folder.appendingPathComponent("agent.json")),
            let values = try? JSONDecoder().decode([String: String].self, from: data), values != agent
        {
            agent = values
        }
        let status = Job.current()
        if status != job { job = status }
        if Date().timeIntervalSince(now) > 30 { now = Date() }
    }
    func start(_ preview: Bool) {
        reload()
        if preview { return }
        send("status")
        jobTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
        if !busy { run(["scan"]) }
    }
    func run(_ args: [String], then: (() -> Void)? = nil) {
        guard !busy else { return }
        operation = args.first
        target = args.dropFirst().first
        waiting = true
        do {
            let task = try startWorker(helper, args)
            child = task
            task.terminationHandler = { [weak self] task in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.operation = nil
                    self.target = nil
                    self.waiting = false
                    self.child = nil
                    self.reload()
                    if task.terminationStatus != 0 {
                        self.issue = self.job?.failure == true ? self.job?.label : "任务未启动，请稍后重试。"
                    } else {
                        if args.first == "import", let last = self.db.records.last { self.page = .item(last.id) }
                        then?()
                    }
                }
            }
        } catch {
            operation = nil
            target = nil
            waiting = false
            issue = "未能启动签名工具，请重新打开应用。"
        }
    }
    func settings(auto: Bool? = nil, hours: Int? = nil, days: Int? = nil) {
        run(["settings", (auto ?? db.auto) ? "1" : "0", String(days ?? db.days), String(hours ?? db.hours)])
    }
    func send(_ action: String) {
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("com.btorn.RenewalDesk.preferences"),
            object: action, userInfo: nil, deliverImmediately: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.reload() }
    }
    func pick() {
        let dialog = NSOpenPanel()
        dialog.title = "添加应用"
        dialog.message = "选择有权签名的 IPA、Xcode 工程或工作区。"
        dialog.canChooseDirectories = false
        dialog.allowsMultipleSelection = false
        dialog.allowedContentTypes = ["ipa", "xcodeproj", "xcworkspace"].compactMap {
            UTType(filenameExtension: $0)
        }
        if dialog.runModal() == .OK, let url = dialog.url { inbound = Inbound(url: url) }
    }
    func accept(_ url: URL) {
        guard !busy else {
            issue = "请等待当前任务完成。"
            return
        }
        if ["ipa", "xcodeproj", "xcworkspace"].contains(url.pathExtension.lowercased()) {
            inbound = Inbound(url: url)
        } else {
            issue = "请选择 IPA、Xcode 工程或工作区。"
        }
    }
}

@MainActor
final class WindowDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow?
    let model = Model()
    var budget: DispatchSourceTimer?
    func fitTitleBar() {
        guard let w = window else { return }
        let controls: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let depth =
            controls.compactMap { w.standardWindowButton($0) }.filter { !$0.isHidden }
            .map { button in w.frame.height - button.convert(button.bounds, to: nil).minY }.max() ?? 0
        let inset = max(36, ceil(depth) + 12)
        if model.titlebarInset != inset { model.titlebarInset = inset }
    }
    func windowDidResize(_ notification: Notification) { fitTitleBar() }
    func windowDidEndLiveResize(_ notification: Notification) { fitTitleBar() }
    func windowDidEnterFullScreen(_ notification: Notification) { fitTitleBar() }
    func windowDidExitFullScreen(_ notification: Notification) { fitTitleBar() }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let preview = CommandLine.arguments.contains("--preview")
        model.start(preview)
        if preview && CommandLine.arguments.contains("--settings") { model.page = .settings }
        if preview && CommandLine.arguments.contains("--history") { model.page = .history }
        if CommandLine.arguments.contains("--discovery") { model.page = .discovery }
        let view = NSHostingView(rootView: Home(model: model))
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 580),
            styleMask: [.titled, .resizable, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered,
            defer: false)
        w.title = "续签助手"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 775, height: 525)
        w.contentView = view
        w.setContentSize(NSSize(width: 840, height: 580))
        w.center()
        w.delegate = self
        self.window = w
        fitTitleBar()
        if !preview {
            w.setFrameAutosaveName("Management")
            w.makeKeyAndOrderFront(nil)
            fitTitleBar()
            NSApp.activate(ignoringOtherApps: true)
            try? write(
                ["pid": Int(getpid()), "window": w.windowNumber], to: folder.appendingPathComponent("manager.json")
            )
        }
        if preview {
            if CommandLine.arguments.contains("--dark") { w.appearance = NSAppearance(named: .darkAqua) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                view.layoutSubtreeIfNeeded()
                if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    try? bitmap.representation(using: .png, properties: [:])?.write(
                        to: URL(fileURLWithPath: CommandLine.arguments.last!))
                }
                NSApp.terminate(nil)
            }
        } else {
            budget = limitMemory(128) { DispatchQueue.main.async { NSApp.terminate(nil) } }
        }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        window?.makeKeyAndOrderFront(nil)
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) {
        if !CommandLine.arguments.contains("--preview") {
            try? fm.removeItem(at: folder.appendingPathComponent("manager.json"))
        }
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        if let first = urls.first { model.accept(first) }
    }
}
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = WindowDelegate()
    app.setActivationPolicy(.regular)
    let main = NSMenu()
    let appMenu = NSMenu()
    appMenu.addItem(withTitle: "关闭续签管理", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    appMenu.addItem(withTitle: "退出管理窗口", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    let edit = NSMenu(title: "编辑")
    for (title, sel, key) in [
        ("剪切", "cut:", "x"), ("复制", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a"),
    ] {
        edit.addItem(withTitle: title, action: NSSelectorFromString(sel), keyEquivalent: key)
    }
    for menu in [appMenu, edit] {
        let item = NSMenuItem()
        item.submenu = menu
        main.addItem(item)
    }
    app.mainMenu = main
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
