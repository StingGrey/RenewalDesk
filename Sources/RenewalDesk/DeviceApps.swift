import AppKit
import RenewCore
import SwiftUI
import UniformTypeIdentifiers

struct DeviceApps: View {
    @ObservedObject var model: Model
    @State private var requested: URL?
    @State private var showOthers = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var device: Device? { model.slotDevice }
    private var apps: [DeviceApp] { (model.db.discovered ?? []).filter { $0.device.udid == device?.udid } }
    private var known: [DeviceApp] { apps.filter { model.db.isManaged($0) || $0.profileID != nil } }
    private var other: [DeviceApp] { apps.filter { !model.db.isManaged($0) && $0.profileID == nil } }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("设备应用").font(.system(size: 23, weight: .bold))
                Spacer()
                Picker(
                    "设备",
                    selection: Binding(
                        get: { device?.id ?? "" },
                        set: { v in
                            model.selectedDeviceUDID = model.db.devices.first { $0.id == v }?.udid
                            model.run(["discover", v])
                        })
                ) {
                    ForEach(model.db.devices) { d in Text(d.name + " · " + String(d.udid.suffix(4))).tag(d.id) }
                }.labelsHidden().frame(maxWidth: 185).disabled(model.busy)
                Button {
                    if let device { model.run(["discover", device.id]) }
                } label: {
                    if model.operation == "discover" && model.target == device?.id {
                        Text("扫描中…")
                    } else {
                        Text("扫描设备")
                    }
                }.glassAction(prominent: true).disabled(model.busy || device == nil)
            }
            if let device {
                HStack {
                    Image(systemName: "iphone.gen3")
                    Text(model.db.isLive(device) ? "已连接" : "等待连接")
                    if let last = model.db.slotScans?[device.udid]?.scanned ?? apps.first?.seen {
                        Text("· 最近扫描 " + formatted(last))
                    }
                }.font(.callout).foregroundStyle(.secondary)
                HStack {
                    Label("签名槽位", systemImage: "square.grid.2x2")
                    Spacer()
                    SigningSlots(model: model, device: device).id(device.udid)
                }.padding(.vertical, 12).padding(.horizontal, 14)
                    .panelGlass(radius: 14)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if known.isEmpty {
                        Text(model.busy ? "正在读取设备应用…" : "尚未匹配到本机开发签名。请连接设备并重新扫描。")
                            .foregroundStyle(.secondary).padding(.vertical, 12)
                    }
                    ForEach(known) { app in
                        HStack(spacing: 12) {
                            if let match = record(app) {
                                AppBadge(entry: match, size: 38)
                            } else {
                                Image(systemName: "app.dashed").font(.system(size: 30)).foregroundStyle(.secondary)
                                    .frame(width: 38)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(app.name).font(.headline)
                                Text("\(app.version) (\(app.build)) · \(app.bundle)").font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle).help(app.bundle)
                                if let note = app.note, record(app) == nil {
                                    Text(note).font(.caption).foregroundStyle(.orange)
                                }
                            }
                            Spacer()
                            if let item = record(app) {
                                Button {
                                    model.page = .item(item.id)
                                } label: {
                                    Label(
                                        item.version == app.version && item.build == app.build ? "已管理" : "版本有变化",
                                        systemImage: "chevron.right")
                                }.buttonStyle(.plain).foregroundStyle(Color.ocean)
                            } else {
                                Button("关联签名包…") { link(app) }.glassAction().disabled(model.busy)
                            }
                        }
                        Divider()
                    }
                    if !other.isEmpty {
                        DisclosureGroup("未匹配本机描述文件 · \(other.count)", isExpanded: $showOthers) {
                            VStack(alignment: .leading, spacing: 9) {
                                Text("开发构建标记不代表免费签名名额。以下应用不会自动加入。").font(.caption).foregroundStyle(.secondary)
                                ForEach(other) { app in
                                    HStack {
                                        Text(app.name)
                                        Spacer()
                                        Text(app.version + " (" + app.build + ")").foregroundStyle(.secondary)
                                    }
                                }
                            }.padding(.vertical, 9)
                        }
                    }
                    HStack {
                        Text("自动匹配目录").font(.headline)
                        Spacer()
                        Button("添加目录…") { chooseFolder() }.disabled(model.busy || device == nil)
                    }.padding(.top, 6)
                    Text("只扫描所选目录第一层的已签名 IPA。应用、版本、设备、证书和描述文件全部匹配才会接管，不会重装。")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ForEach(model.db.trustedFolders ?? [], id: \.self) { dir in
                        HStack {
                            Image(systemName: "folder")
                            Text((dir as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(
                                .middle
                            ).help(dir)
                            Spacer()
                            Button("移除目录") { model.run(["untrust", dir]) }.disabled(model.busy)
                        }
                    }
                }.padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
                    .animation(reduced ? nil : .snappy(duration: 0.27), value: showOthers)
            }
        }.padding(.horizontal, 30).padding(.top, 41).padding(.bottom, 10)
            .alert(
                "信任这个安装包目录？", isPresented: Binding(get: { requested != nil }, set: { if !$0 { requested = nil } }),
                presenting: requested
            ) { url in
                Button("取消", role: .cancel) {}
                Button("仅匹配一次") { if let d = device { model.run(["discover", d.id, url.path]) } }
                Button("允许自动匹配") { if let d = device { model.run(["trust", d.id, url.path]) } }
            } message: { url in
                Text("仅选择自己管理的目录。匹配到唯一的同版本开发签名包时会自动加入续签。\n" + url.path)
            }
    }
    func record(_ app: DeviceApp) -> Record? {
        model.db.records.first { $0.device.udid == app.device.udid && $0.bundle == app.bundle }
    }
    func link(_ app: DeviceApp) {
        let panel = NSOpenPanel()
        panel.title = "选择与「\(app.name)」匹配的已签名 IPA"
        panel.message = "核对通过后仅归档到本机并加入续签，不覆盖当前安装。"
        if let type = UTType(filenameExtension: "ipa") { panel.allowedContentTypes = [type] }
        if panel.runModal() == .OK, let url = panel.url { model.run(["link", app.id, url.path]) }
    }
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "选择包含已签名 IPA 的文件夹"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        if panel.runModal() == .OK { requested = panel.url }
    }
}
