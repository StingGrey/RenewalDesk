import AppKit
import RenewCore
import ServiceManagement
import SwiftUI

extension Color {
    static let ocean = Color(
        nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(red: 0.40, green: 0.70, blue: 1, alpha: 1)
                : NSColor(red: 0.08, green: 0.34, blue: 0.80, alpha: 1)
        })
    static let tealInk = Color(
        nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(red: 0.35, green: 0.85, blue: 0.62, alpha: 1)
                : NSColor(red: 0.01, green: 0.46, blue: 0.30, alpha: 1)
        })
}
struct AppBadge: View {
    let entry: Record
    let size: CGFloat
    var body: some View {
        Group {
            if let image = NSImage(contentsOf: entry.icon) {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                RoundedRectangle(cornerRadius: size * 0.22).fill(Color.ocean.gradient)
                    .overlay(
                        Text(String(entry.name.prefix(1))).font(.system(size: size * 0.55, weight: .semibold))
                            .foregroundStyle(.white))
            }
        }.frame(width: size, height: size).clipShape(
            RoundedRectangle(cornerRadius: size * 0.23, style: .continuous)
        )
        .overlay(RoundedRectangle(cornerRadius: size * 0.23).stroke(.primary.opacity(0.09), lineWidth: 0.6))
        .transaction { $0.animation = nil }
        .accessibilityHidden(true)
    }
}
struct Home: View {
    @ObservedObject var model: Model
    @State private var dropping = false
    @Environment(\.colorScheme) var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Namespace private var selection
    private var pageTransition: AnyTransition {
        guard !reduced else { return .identity }
        return .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.18)),
            removal: .opacity.animation(.easeIn(duration: 0.14)))
    }
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("签名助手").font(.system(size: 20, weight: .bold))
                    Spacer()
                    Button {
                        model.pick()
                    } label: {
                        Image(systemName: "plus").font(.system(size: 13, weight: .medium)).foregroundStyle(
                            Color.ocean
                        ).frame(
                            width: 24, height: 24)
                    }
                    .buttonStyle(.plain).glassCircle().help("导入 IPA 或 Xcode 项目").keyboardShortcut("o")
                    .disabled(
                        model.busy)
                }.padding(.horizontal, 20).padding(.top, 15).padding(.bottom, 19)
                HStack(spacing: 4) {
                    Text("我的应用 · \(model.db.records.count)").font(.system(size: 11, weight: .medium))
                        .rollingNumber(Double(model.db.records.count))
                        .foregroundStyle(scheme == .dark ? Color.white.opacity(0.78) : Color.black.opacity(0.67))
                    Spacer(minLength: 2)
                    if let device = model.slotDevice {
                        SigningSlots(model: model, device: device, compact: true).id(device.udid)
                    } else {
                        Text("槽位待扫描").font(.caption).foregroundStyle(.secondary)
                    }
                }.lineLimit(1).padding(.leading, 20).padding(.trailing, 16).padding(.bottom, 7)
                sidebarNavigation
                HStack(spacing: 6) {
                    Circle().fill(model.db.auto ? Color.tealInk : Color.secondary).frame(width: 7, height: 7)
                    Text(model.db.auto ? "自动续签已开启" : "自动续签已暂停")
                    Spacer()
                }.foregroundStyle(.secondary).font(.caption).padding(20)
            }.frame(width: 213).frame(maxHeight: .infinity)
                .foregroundStyle(scheme == .dark ? Color.white : Color(red: 0.10, green: 0.15, blue: 0.22))
                .panelGlass(radius: 24).padding(.leading, 10).padding(.bottom, 10)
                .padding(.top, max(36, model.titlebarInset))
            VStack(spacing: 0) {
                // Keep the app header in place when changing records. Only the progress
                // meter and text should replay their entry effects.
                ZStack {
                    if let entry = model.entry {
                        Detail(model: model, r: entry).transition(.identity)
                    } else {
                        panel.id(model.page).transition(pageTransition)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .animation(reduced ? nil : .smooth(duration: 0.28), value: model.entry == nil ? model.page : nil)
                Divider()
                HStack(spacing: 9) {
                    JobStatus(model: model)
                    Spacer()
                    Button("立即检查") { model.run(["check"]) }.glassAction().foregroundStyle(
                        scheme == .dark ? Color.white : Color.black
                    ).controlSize(.regular).disabled(model.busy).keyboardShortcut("r")
                }.font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 30).frame(height: 54)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.background(WindowTint()).ignoresSafeArea().frame(minWidth: 775, minHeight: 525)
            .tint(.ocean)
            .overlay {
                if dropping {
                    ZStack {
                        RoundedRectangle(cornerRadius: 18).fill(Color.ocean.opacity(0.06))
                            .strokeBorder(Color.ocean, style: StrokeStyle(lineWidth: 2, dash: [8, 5])).padding(5)
                        Label("松开以添加应用", systemImage: "arrow.down.app.fill")
                            .font(.headline).padding(.horizontal, 20).padding(.vertical, 14)
                            .background(.regularMaterial, in: Capsule()).shadow(
                                color: .black.opacity(0.12), radius: 12
                            )
                    }.allowsHitTesting(false).transition(.opacity)
                }
            }
            .animation(reduced ? nil : .smooth(duration: 0.18), value: dropping)
            .dropDestination(for: URL.self) { urls, _ in
                guard let file = urls.first else { return false }
                model.accept(file)
                return true
            } isTargeted: {
                dropping = $0
            }
            .sheet(item: $model.inbound) { chosen in ImportPanel(model: model, file: chosen.url) }
            .alert(
                "任务未完成", isPresented: Binding(get: { model.issue != nil }, set: { if !$0 { model.issue = nil } })
            ) {
                Button("知道了") {}
            } message: {
                Text(model.issue ?? "")
            }
            .alert(
                "移出管理？",
                isPresented: Binding(get: { model.confirm != nil }, set: { if !$0 { model.confirm = nil } }),
                presenting: model.confirm
            ) { item in
                Button("取消", role: .cancel) {}
                Button("移出管理", role: .destructive) { model.run(["remove", item.id]) }
            } message: { r in
                Text("将删除 Mac 保存的「\(r.name)」续签归档，手机上的应用和数据不受影响。")
            }
    }
    @ViewBuilder private var panel: some View {
        if model.page == .discovery {
            DeviceApps(model: model)
        } else if model.page == .settings {
            Preferences(model: model)
        } else if model.page == .history {
            History(model: model)
        } else {
            ContentUnavailableView {
                Label("添加第一个应用", systemImage: "arrow.down.app")
            } description: {
                Text("将 IPA 或 Xcode 项目拖到这里，使用本机的 Apple 开发者团队签名。")
            } actions: {
                Button("选择文件…") { model.pick() }.glassAction(prominent: true)
            }
        }
    }

    // Resolve both navigation regions in the same coordinate space. The glass must
    // be a sibling behind the scroll view, so it never samples the row text or icons.
    private var sidebarNavigation: some View {
        navigationRows.backgroundPreferenceValue(NavigationBounds.self) { bounds in
            GeometryReader { proxy in
                if let anchor = bounds.selected {
                    let rect = proxy[anchor]
                    let viewport = bounds.viewport.map { proxy[$0] }
                    let visible = model.entry != nil ? rect.intersection(viewport ?? rect) : rect
                    if !visible.isEmpty {
                        selectionGlass(in: visible)
                    }
                }
            }
            .animation(reduced ? nil : .default, value: model.page)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private var navigationRows: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 3) {
                    ForEach(model.db.records) { r in
                        nav(.item(r.id)) {
                            AppBadge(entry: r, size: 32)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(r.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                Text(r.device.name).font(.system(size: 11)).foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if r.lastError != nil {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            } else if !model.db.auto || !r.enabled {
                                Image(systemName: "pause.circle").foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button {
                        model.pick()
                    } label: {
                        Label("添加应用", systemImage: "plus.circle").frame(
                            maxWidth: .infinity, alignment: .leading
                        ).padding(11)
                    }.buttonStyle(.plain).foregroundStyle(Color.ocean).disabled(model.busy)
                }.padding(.horizontal, 10)
            }
            .transformAnchorPreference(key: NavigationBounds.self, value: .bounds) { $0.viewport = $1 }
            Spacer()
            Divider().padding(.horizontal, 16).padding(.bottom, 10)
            VStack(spacing: 2) {
                nav(.discovery) {
                    Label("设备应用", systemImage: "iphone.gen3")
                    Spacer()
                    if model.db.availableCount > 0 {
                        Text(String(model.db.availableCount)).font(.caption.bold()).foregroundStyle(
                            Color.ocean)
                    }
                }
                nav(.history) {
                    Label("续签日志", systemImage: "clock.arrow.circlepath")
                    Spacer()
                }
                nav(.settings) {
                    Label("设置", systemImage: "gearshape")
                    Spacer()
                }
            }.padding(.horizontal, 10)
        }
    }

    @ViewBuilder private func selectionGlass(in rect: CGRect) -> some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer {
                Color.clear
                    .frame(width: rect.width, height: rect.height)
                    .glassEffect(.regular.tint(.ocean.opacity(0.18)), in: .rect(cornerRadius: 16))
                    .glassEffectID("sidebar-selection", in: selection)
                    .glassEffectTransition(reduced ? .identity : .matchedGeometry)
                    .position(x: rect.midX, y: rect.midY)
            }
        } else {
            Color.clear.panelGlass(radius: 16, tint: .ocean.opacity(0.18))
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
        }
    }

    private func nav<Content: View>(_ page: Page, @ViewBuilder content: () -> Content) -> some View {
        Button {
            model.page = page
        } label: {
            HStack(spacing: 10) { content() }.padding(.horizontal, 11).padding(.vertical, 9).contentShape(
                Rectangle()
            )
        }.buttonStyle(.plain)
            .accessibilityAddTraits(model.page == page ? .isSelected : [])
            .anchorPreference(key: NavigationBounds.self, value: .bounds) {
                .init(selected: model.page == page ? $0 : nil)
            }
    }
}

private struct NavigationBounds: PreferenceKey {
    struct Value {
        var selected: Anchor<CGRect>?
        var viewport: Anchor<CGRect>?
    }
    static let defaultValue = Value()
    static func reduce(value: inout Value, nextValue: () -> Value) {
        let next = nextValue()
        value.selected = next.selected ?? value.selected
        value.viewport = next.viewport ?? value.viewport
    }
}

struct Detail: View {
    @ObservedObject var model: Model
    let r: Record
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        let auto = model.db.auto && r.enabled
        let online = model.db.isLive(r.device)
        let renewing = model.operation == "renew" && model.target == r.id
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    AppBadge(entry: r, size: 60)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(r.name).font(.system(size: 23, weight: .bold)).lineLimit(1)
                        Text("版本 \(r.version) (\(r.build))").font(.subheadline).foregroundStyle(.secondary)
                    }.padding(.leading, 6).reveal(after: 0.035).id(r.id)
                    Spacer()
                    Button {
                        if model.entry?.id == r.id { model.run(["renew", r.id]) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.clockwise")
                            Text(renewing ? "正在续签" : "立即续签")
                        }.padding(.horizontal, 5).animation(reduced ? nil : .smooth(duration: 0.2), value: renewing)
                    }.glassAction(prominent: true).controlSize(.large).disabled(model.busy)
                    Menu {
                        Button("显示原始 IPA") { NSWorkspace.shared.activateFileViewerSelecting([r.source]) }
                        Button("复制应用标识") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(r.bundle, forType: .string)
                        }
                        Divider()
                        Button("移出管理", role: .destructive) { model.confirm = r }
                    } label: {
                        Image(systemName: "ellipsis").font(.title3)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().glassCircle().disabled(
                        model.busy)
                }.padding(.bottom, 25)
                Lifetime(entry: r, now: model.now)
                    .id(r.id)
                if let error = r.lastError {
                    Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                        .padding(.top, 12)
                }
                VStack(spacing: 0) {
                    line("iphone", "目标设备") {
                        Text(
                            r.device.name
                                + (r.device.os.isEmpty
                                    ? ""
                                    : " · " + (r.device.name.contains("iPad") ? "iPadOS " : "iOS ") + r.device.os))
                        HStack(spacing: 5) {
                            Circle().fill(online ? Color.tealInk : .secondary).frame(width: 6, height: 6)
                            Text(online ? "已连接" : model.db.live[r.device.id] == nil ? "未连接" : "待检查")
                        }.foregroundStyle(online ? Color.tealInk : Color.secondary).font(.caption)
                            .animation(reduced ? nil : .smooth(duration: 0.22), value: online)
                    }
                    Divider()
                    line("signature", "应用标识") {
                        Text(r.bundle).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    if let bypass = model.db.bypass(for: r.device) {
                        let currentPath = model.db.discovered?.first {
                            $0.device.udid == r.device.udid && $0.bundle == r.bundle
                        }?.bundlePath
                        let status = bypass.xattrStatus(for: r.bundle, currentPath: currentPath)
                        let checking = model.operation == "slots" && model.target == r.device.id
                        let bypassing = model.operation == "bypass-run" && model.target == r.device.id
                        Divider()
                        line("checkmark.shield", "xattr 标记") {
                            HStack(spacing: 8) {
                                switch status {
                                case .removed:
                                    Label("已移除", systemImage: "checkmark.circle.fill")
                                        .foregroundStyle(Color.tealInk)
                                case .present:
                                    Label("未移除（占名额）", systemImage: "exclamationmark.circle.fill")
                                        .foregroundStyle(.orange)
                                case .unknown:
                                    Text(bypass.pending.contains(r.bundle) ? "待绕过" : "未核对")
                                        .foregroundStyle(bypass.pending.contains(r.bundle) ? .orange : .secondary)
                                }
                                if model.db.bypassTool(for: r.device) != nil {
                                    Button(bypassing ? "移除中…" : "隔空移除") {
                                        model.run(["bypass-run", r.device.id])
                                    }.controlSize(.small).disabled(model.busy)
                                        .help("远程唤醒手机上的 lara-f2 自动移除所有侧载应用的 xattr（需手机亮屏解锁）")
                                }
                                Button {
                                    model.run(["slots", r.device.id])
                                } label: {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 12))
                                }.buttonStyle(.plain).foregroundStyle(.secondary)
                                    .disabled(model.busy)
                                    .help(checking ? "正在核对 lara 日志…" : "读取设备 lara 日志核对当前容器的 xattr 标记")
                            }
                        }
                    }
                    Divider()
                    line("arrow.triangle.2.circlepath", "自动续签") {
                        Text(auto ? "提前 \(model.db.days) 天" : model.db.auto ? "已暂停" : "全局已暂停").foregroundStyle(
                            .secondary)
                        Toggle(
                            "自动续签", isOn: Binding(get: { r.enabled }, set: { _ in model.run(["toggle", r.id]) })
                        )
                        .toggleStyle(.switch).labelsHidden().controlSize(.small).disabled(
                            model.busy || !model.db.auto)
                    }
                    Divider()
                    line("calendar.badge.clock", r.retry != nil ? "重试时间" : "预计续签") {
                        if auto {
                            Text(formatted(max(r.retry ?? r.due(days: model.db.days), Date()), year: true))
                                .monospacedDigit()
                        } else {
                            Text("已暂停").foregroundStyle(.secondary)
                        }
                    }
                }.padding(.top, 14)
                    .animation(reduced ? nil : .smooth(duration: 0.24), value: auto)
                if let last = r.lastSuccess {
                    Label("最近一次续签成功   " + formatted(last), systemImage: "checkmark.circle.fill")
                        .font(.callout).foregroundStyle(Color.tealInk).padding(.top, 16)
                }
            }.padding(.horizontal, 30).padding(.top, 41).padding(.bottom, 18)
        }.allowsHitTesting(model.entry?.id == r.id)
    }
    private func line<C: View>(_ symbol: String, _ label: String, @ViewBuilder value: () -> C) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
            Text(label)
            Spacer()
            value()
        }.frame(minHeight: 44)
    }
}

struct Lifetime: View {
    let entry: Record
    let now: Date
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var drawn = false
    var body: some View {
        let span = max(1, entry.expiration.timeIntervalSince(entry.issued))
        let remaining = max(0, min(1, entry.expiration.timeIntervalSince(now) / span))
        let tint: Color =
            remaining <= 0.01 ? .red : entry.expiration.timeIntervalSince(now) < 86400 ? .orange : .ocean
        let parts = max(1, min(14, Int(round(span / 86400))))
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("签名有效期").font(.headline)
                Spacer()
                Text(entry.remaining(now)).font(.system(size: 22, weight: .semibold, design: .rounded))
                    .monospacedDigit().foregroundStyle(tint)
                    .rollingNumber(ceil(entry.expiration.timeIntervalSince(now) / 60))
            }
            HStack(spacing: 4) {
                ForEach(0..<parts, id: \.self) { i in
                    let amount = max(0, min(1, remaining * Double(parts) - Double(i)))
                    GeometryReader { proxy in
                        Capsule().fill(tint.opacity(0.15))
                            .overlay(alignment: .leading) {
                                Capsule().fill(tint.gradient)
                                    .frame(width: proxy.size.width * (drawn || reduced ? amount : 0))
                                    .animation(
                                        reduced ? nil : .smooth(duration: 0.34).delay(0.1 + Double(i) * 0.04),
                                        value: drawn
                                    )
                                    .animation(reduced ? nil : .smooth(duration: 0.42), value: amount)
                            }
                    }
                }
            }.frame(height: 8).accessibilityHidden(true)
            HStack {
                Text("签发  " + formatted(entry.issued))
                Spacer()
                Text("到期  " + formatted(entry.expiration, year: true))
            }.font(.system(size: 12)).foregroundStyle(.primary.opacity(0.7))
        }.padding(20).panelGlass(radius: 22)
            .onAppear { drawn = true }
    }
}
