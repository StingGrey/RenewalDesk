import RenewCore
import SwiftUI

struct SigningSlots: View {
    @ObservedObject var model: Model
    let device: Device
    var compact = false
    @State private var showingDetails = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var scan: SlotSnapshot? { model.db.slotScans?[device.udid] }
    private var bypass: BypassState? { model.db.bypass(for: device) }
    private var summary: String {
        if let scan { return scan.summary(at: model.now, bypass: bypass) }
        if let bypass { return bypass.needsBypass ? "需先绕过 · 待扫描" : "绕过模式 · 待扫描" }
        return "待扫描"
    }
    private var level: SlotSnapshot.Level {
        if let scan { return scan.level(at: model.now, bypass: bypass) }
        return bypass?.needsBypass == true ? .full : .unknown
    }
    private var remaining: Double {
        guard let scan else { return -1 }
        return bypass != nil ? Double(scan.occupants.count) : Double(scan.available)
    }
    private var refreshing: Bool { model.operation == "slots" && model.target == device.id }
    private var bypassing: Bool { model.operation == "bypass-run" && model.target == device.id }
    private var tint: Color {
        switch level {
        case .full:
            return scheme == .dark
                ? Color(red: 1, green: 0.45, blue: 0.45) : Color(red: 0.72, green: 0.08, blue: 0.12)
        case .lastSlot:
            return scheme == .dark ? Color(red: 1, green: 0.84, blue: 0.26) : Color(red: 0.48, green: 0.32, blue: 0)
        case .available: return .tealInk
        case .unknown: return .secondary
        }
    }
    private var bundles: [String] { scan?.occupants.keys.sorted() ?? [] }

    var body: some View {
        Button {
            showingDetails.toggle()
        } label: {
            if compact {
                Text(
                    scan?.sidebarTitle(at: model.now, bypass: bypass)
                        ?? (bypass?.needsBypass == true ? "待绕过" : bypass != nil ? "绕过待扫描" : "槽位待扫描")
                )
                    .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                    .rollingNumber(remaining)
                    .foregroundStyle(tint).fixedSize()
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .panelGlass(radius: 20, tint: level == .lastSlot ? .yellow.opacity(0.17) : tint.opacity(0.14))
                    .contentShape(Capsule())
                    .keyframeAnimator(initialValue: 1.0, trigger: reduced ? nil : scan?.scanned) { chip, scale in
                        chip.scaleEffect(scale)
                    } keyframes: { _ in
                        CubicKeyframe(1.08, duration: 0.14)
                        SpringKeyframe(1.0, duration: 0.34, spring: .bouncy)
                    }
            } else {
                fullLabel
            }
        }.buttonStyle(.plain)
            .animation(reduced ? nil : .smooth(duration: 0.35), value: level)
            .accessibilityLabel("\(device.name) 个人签名槽位").accessibilityValue(summary)
            .help("\(device.name) · 个人签名槽位\(summary)，点按查看详情或刷新")
            .popover(isPresented: $showingDetails) { details.lineLimit(nil) }
    }

    private var fullLabel: some View {
        HStack(spacing: 9) {
            if let scan {
                HStack(spacing: 4) {
                    if bypass != nil {
                        let visible = Array(bundles.prefix(5))
                        ForEach(visible, id: \.self) { bundle in
                            badge(bundle, size: 19)
                        }
                        if bundles.count > visible.count {
                            Text("+\(bundles.count - visible.count)")
                                .font(.system(size: 10, weight: .semibold)).monospacedDigit()
                                .foregroundStyle(tint)
                                .padding(.horizontal, 5).frame(height: 19)
                                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                        }
                    } else {
                        ForEach(bundles.prefix(SlotSnapshot.capacity), id: \.self) { bundle in
                            badge(bundle, size: 19)
                        }
                        if bundles.count > SlotSnapshot.capacity {
                            Text("+\(bundles.count - SlotSnapshot.capacity)")
                                .font(.system(size: 10, weight: .semibold)).monospacedDigit()
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5).frame(height: 19)
                                .background(.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
                        }
                        ForEach(0..<scan.available, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 5)
                                .strokeBorder(tint.opacity(0.85), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                                .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                                .frame(width: 19, height: 19)
                                .overlay {
                                    Image(systemName: scan.isPartial(bypass: nil) ? "questionmark" : "plus")
                                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(tint)
                                }
                        }
                    }
                }.accessibilityHidden(true)
                    .transaction { $0.animation = nil }
            }
            Text(summary).fontWeight(.medium).monospacedDigit().foregroundStyle(tint).rollingNumber(remaining)
            Image(systemName: "info.circle").foregroundStyle(.secondary)
        }.contentShape(Rectangle())
    }

    @ViewBuilder private func badge(_ bundle: String, size: CGFloat) -> some View {
        if let entry = model.db.records.first(where: { $0.device.udid == device.udid && $0.bundle == bundle }) {
            AppBadge(entry: entry, size: size)
        } else {
            RoundedRectangle(cornerRadius: size * 0.23).fill(Color.ocean.gradient)
                .frame(width: size, height: size)
                .overlay {
                    Text(String((scan?.occupants[bundle] ?? "").prefix(1)))
                        .font(.system(size: size * 0.55, weight: .semibold)).foregroundStyle(.white)
                }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("个人签名槽位").font(.headline)
                Spacer()
                Button {
                    model.run(["slots", device.id])
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.clockwise")
                        Text(refreshing ? "刷新中" : "刷新")
                    }
                }.disabled(model.busy)
            }
            HStack {
                Text(device.name).lineLimit(1)
                Spacer()
                Text(summary).monospacedDigit().foregroundStyle(tint).fixedSize().rollingNumber(remaining)
            }
            Toggle(
                "3 App Bypass 兼容模式",
                isOn: Binding(
                    get: { bypass != nil },
                    set: { model.run(["bypass-toggle", device.udid, $0 ? "1" : "0"]) })
            ).toggleStyle(.switch).controlSize(.small).disabled(model.busy)
            if let bypass {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("本轮已装/续签 \(bypass.batchUsed) / \(BypassState.batchLimit)")
                            .font(.callout).monospacedDigit()
                            .foregroundStyle(bypass.needsBypass ? tint : .secondary)
                        Spacer()
                        Button("已完成绕过") {
                            model.run(["bypass-confirm", device.udid])
                        }.controlSize(.small)
                            .disabled(model.busy || (bypass.pending.isEmpty && !bypass.awaitingBypass))
                    }
                    if model.db.bypassTool(for: device) != nil {
                        Button {
                            model.run(["bypass-run", device.id])
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "bolt.horizontal.circle")
                                Text(bypassing ? "正在隔空移除 xattr…" : "隔空移除 xattr")
                            }.frame(maxWidth: .infinity)
                        }.glassAction(prominent: bypass.needsBypass).controlSize(.small).disabled(model.busy)
                            .help("远程唤醒手机上的 lara-f2 执行 -3appbypass（需手机亮屏解锁）")
                    }
                    if bypass.needsBypass {
                        Text("请保持 \(device.name) 亮屏解锁后点「隔空移除 xattr」，或在手机手动运行 lara-f2。")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    if let confirmed = bypass.lastConfirmed {
                        Text("上次确认绕过  " + formatted(confirmed)).font(.caption).foregroundStyle(.secondary)
                    }
                    if let synced = bypass.lastLogSync {
                        Text("已核对 lara 日志  " + formatted(synced)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if let scan {
                Divider()
                let deviceApps = (model.db.discovered ?? []).filter { $0.device.udid == device.udid }
                let rows = VStack(alignment: .leading, spacing: 8) {
                    ForEach(bundles, id: \.self) { bundle in
                        HStack(spacing: 9) {
                            badge(bundle, size: 24)
                            Text(scan.occupants[bundle] ?? bundle).lineLimit(1).help(bundle)
                            Spacer()
                            if let bypass {
                                let currentPath = deviceApps.first { $0.bundle == bundle }?.bundlePath
                                let status = bypass.xattrStatus(for: bundle, currentPath: currentPath)
                                switch status {
                                case .removed:
                                    Label("已移除", systemImage: "checkmark.circle.fill")
                                        .foregroundStyle(Color.tealInk).font(.callout)
                                case .present:
                                    Text("xattr 未移除").foregroundStyle(.orange).font(.callout)
                                case .unknown:
                                    let pending = bypass.pending.contains(bundle)
                                    Text(pending ? "待绕过" : "未核对")
                                        .foregroundStyle(pending ? .orange : .secondary).font(.callout)
                                }
                            } else {
                                Text("已占用").foregroundStyle(.secondary).font(.callout)
                            }
                        }
                    }
                }
                if bundles.count > 5 {
                    ScrollView { rows }.frame(maxHeight: 175)
                } else {
                    rows
                }
                if scan.isPartial(bypass: bypass) {
                    if bypass == nil && bundles.count > SlotSnapshot.capacity {
                        Text("检测到超过 3 个个人签名应用。如已使用 lara-f2，可开启上方「3 App Bypass 兼容模式」。")
                            .foregroundStyle(.orange)
                    } else {
                        Text("部分签名无法核实，实际剩余数可能更少。请连接设备后刷新。")
                            .foregroundStyle(.orange)
                    }
                } else if bundles.isEmpty {
                    Text("未发现占用槽位的个人签名应用。")
                }
                Text("最近扫描  " + formatted(scan.scanned)).font(.caption).foregroundStyle(.secondary)
            } else {
                Text("连接并解锁设备后，点「刷新」查看剩余槽位。")
            }
            Text(
                bypass != nil
                    ? "适配 lara-f2 等工具，按免费账号 7 天 10 个 App ID 估算。每安装或续签 3 个应用需在手机重新执行绕过；批量续签会优先续签 lara-f2。"
                    : "按每台设备 3 个免费应用估算。同一应用续签只占一个槽位，移出管理不会卸载应用。"
            )
            .font(.callout).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 312, alignment: .leading).padding(18)
    }
}
