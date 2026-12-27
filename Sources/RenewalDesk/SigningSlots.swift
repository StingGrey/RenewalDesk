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
    private var summary: String { scan?.summary(at: model.now) ?? "待扫描" }
    private var level: SlotSnapshot.Level { scan?.level(at: model.now) ?? .unknown }
    private var remaining: Double { Double(scan?.available ?? -1) }
    private var refreshing: Bool { model.operation == "slots" && model.target == device.id }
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
                Text(scan?.sidebarTitle(at: model.now) ?? "槽位待扫描")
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
                    ForEach(bundles.prefix(SlotSnapshot.capacity), id: \.self) { bundle in
                        badge(bundle, size: 19)
                    }
                    ForEach(0..<scan.available, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(tint.opacity(0.85), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                            .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                            .frame(width: 19, height: 19)
                            .overlay {
                                Image(systemName: scan.partial ? "questionmark" : "plus")
                                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(tint)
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
            if let scan {
                Divider()
                ForEach(bundles.prefix(SlotSnapshot.capacity), id: \.self) { bundle in
                    HStack(spacing: 9) {
                        badge(bundle, size: 24)
                        Text(scan.occupants[bundle] ?? bundle).lineLimit(1).help(bundle)
                        Spacer()
                        Text("已占用").foregroundStyle(.secondary).font(.callout)
                    }
                }
                if scan.partial {
                    Text("部分签名无法核实，实际剩余数可能更少。请连接设备后刷新。")
                        .foregroundStyle(.orange)
                } else if bundles.isEmpty {
                    Text("未发现占用槽位的个人签名应用。")
                }
                Text("最近扫描  " + formatted(scan.scanned)).font(.caption).foregroundStyle(.secondary)
            } else {
                Text("连接并解锁设备后，点「刷新」查看剩余槽位。")
            }
            Text("按每台设备 3 个免费应用估算。同一应用续签只占一个槽位，移出管理不会卸载应用。")
                .font(.callout).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 290, alignment: .leading).padding(18)
    }
}
