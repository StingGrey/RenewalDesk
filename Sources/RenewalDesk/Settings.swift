import RenewCore
import ServiceManagement
import SwiftUI

struct Preferences: View {
    @ObservedObject var model: Model
    private var knownDevices: [Device] {
        var seen = Set<String>()
        var result = [Device]()
        for device in model.db.devices + model.db.records.map(\.device) where seen.insert(device.udid).inserted {
            result.append(device)
        }
        return result
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("设置").font(.system(size: 23, weight: .bold)).padding(.horizontal, 30).padding(.top, 41)
            Form {
                Section("后台运行") {
                    Toggle(
                        "登录 Mac 时启动",
                        isOn: Binding(
                            get: { model.agent["login"] == "enabled" },
                            set: { model.send($0 ? "loginOn" : "loginOff") })
                    ).toggleStyle(.switch)
                    if model.agent["login"] == "approval" || model.agent["login"] == "unavailable" {
                        Button("在系统设置中允许此登录项…") { SMAppService.openSystemSettingsLoginItems() }
                    }
                    LabeledContent("菜单栏内存占用", value: (model.agent["memory"] ?? "—") + " MiB")
                    Button("允许到期前 24 小时提醒…") { model.send("notify") }
                }
                Section {
                    Toggle("自动续签", isOn: Binding(get: { model.db.auto }, set: { model.settings(auto: $0) }))
                        .toggleStyle(.switch)
                    Picker("检查间隔", selection: Binding(get: { model.db.hours }, set: { model.settings(hours: $0) }))
                    {
                        ForEach([1, 3, 6, 12, 24], id: \.self) { Text("每 \($0) 小时").tag($0) }
                    }
                    Picker("提前续签", selection: Binding(get: { model.db.days }, set: { model.settings(days: $0) })) {
                        ForEach(1...5, id: \.self) { Text("到期前 \($0) 天").tag($0) }
                    }
                    if model.db.auto && !model.db.records.isEmpty {
                        LabeledContent("下次检查", value: formatted(max(model.db.nextTime(), Date()), year: true))
                    }
                } header: {
                    Text("签名策略")
                } footer: {
                    Text("设备离线时约一小时后重试。关闭窗口后，菜单栏仍会工作。")
                        .foregroundStyle(.secondary)
                }.disabled(model.busy)
                if !knownDevices.isEmpty {
                    Section {
                        ForEach(knownDevices) { device in
                            Toggle(
                                "\(device.name) · 3 App Bypass 兼容模式",
                                isOn: Binding(
                                    get: { model.db.bypass(for: device) != nil },
                                    set: { model.run(["bypass-toggle", device.udid, $0 ? "1" : "0"]) })
                            ).toggleStyle(.switch)
                        }
                    } header: {
                        Text("设备兼容")
                    } footer: {
                        Text("适用于已使用 lara-f2 等工具绕过 3 应用限制的设备。按 10 个 App ID 展示槽位，批量续签满 3 个应用后自动暂停并提醒重新绕过。")
                            .foregroundStyle(.secondary)
                    }.disabled(model.busy)
                }
                Section {
                    Button("打开本机数据目录") { NSWorkspace.shared.open(folder) }
                }
            }.formStyle(.grouped).scrollContentBackground(.hidden).reveal(after: 0.05)
        }.onAppear { model.send("status") }
    }
}

struct History: View {
    @ObservedObject var model: Model
    @State private var confirm = false
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("续签日志").font(.system(size: 23, weight: .bold))
                Spacer()
                Button("复制") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(
                        model.db.events.map { formatted($0.date, year: true) + "  " + $0.message }.joined(
                            separator: "\n"), forType: .string)
                }.disabled(model.db.events.isEmpty)
                Button("清空") { confirm = true }.disabled(model.busy || model.db.events.isEmpty)
            }
            if model.db.events.isEmpty {
                ContentUnavailableView("还没有记录", systemImage: "clock.arrow.circlepath")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(model.db.events.enumerated()), id: \.element.id) { index, event in
                            HStack(alignment: .top, spacing: 12) {
                                Image(
                                    systemName: event.level == 1
                                        ? "checkmark.circle.fill"
                                        : event.level == 2 ? "exclamationmark.triangle.fill" : "info.circle"
                                )
                                .foregroundStyle(
                                    event.level == 1
                                        ? Color.tealInk : event.level == 2 ? Color.orange : Color.secondary)
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(event.message).textSelection(.enabled).fixedSize(
                                        horizontal: false, vertical: true)
                                    Text(formatted(event.date, year: true)).monospacedDigit().font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .reveal(after: index < 5 ? Double(index) * 0.045 : 0)
                                Spacer()
                            }.padding(.vertical, 14)
                            Divider()
                        }
                    }
                }
            }
            Text("仅保留最近 120 条记录，保存在这台 Mac 上。").font(.caption).foregroundStyle(.secondary)
        }.padding(.horizontal, 30).padding(.top, 42).padding(.bottom, 18)
            .alert("清空本机续签日志？", isPresented: $confirm) {
                Button("取消", role: .cancel) {}
                Button("清空", role: .destructive) { model.run(["clear"]) }
            }
    }
}

struct ImportPanel: View {
    @ObservedObject var model: Model
    let file: URL
    @Environment(\.dismiss) var dismiss
    @State private var selected = ""
    @State private var team = ""
    @State private var bundle = ""
    @State private var scheme = ""
    @State private var consent = false
    private var project: Bool { file.pathExtension.lowercased() != "ipa" }
    private var valid: Bool {
        !model.busy && !selected.isEmpty && team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil
            && (bundle.isEmpty || legalBundle(bundle)) && (!project || !scheme.isEmpty) && consent
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("添加应用").font(.title2.bold())
            Label(file.lastPathComponent, systemImage: project ? "hammer" : "doc.zipper").lineLimit(2)
                .textSelection(.enabled)
            Divider()
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 13) {
                GridRow {
                    Text("目标设备")
                    HStack {
                        Picker("设备", selection: $selected) {
                            Text("选择已配对设备").tag("")
                            ForEach(model.db.devices) { d in
                                Text("\(d.name) · \(d.os) · \(d.udid.suffix(4))").tag(d.id)
                            }
                        }.labelsHidden()
                        Button {
                            model.run(["scan"])
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .disabled(model.busy).help("重新检查设备")
                    }
                }
                if let target = model.db.devices.first(where: { $0.id == selected }) {
                    GridRow {
                        Text("签名槽位")
                        SigningSlots(model: model, device: target).id(target.udid)
                    }
                    if model.db.bypass(for: target)?.needsBypass == true {
                        GridRow {
                            Color.clear.frame(width: 1, height: 1)
                            Text("本轮已达 3 个未绕过应用，导入前建议先在手机运行 lara-f2 的 3 App Bypass。")
                                .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                GridRow {
                    Text("开发团队")
                    HStack {
                        TextField("Xcode Team ID", text: $team)
                        Menu("选取") { ForEach(model.db.teams, id: \.self) { id in Button(id) { team = id } } }
                            .fixedSize().disabled(model.db.teams.isEmpty)
                    }
                }
                if project {
                    GridRow {
                        Text("构建方案")
                        TextField("Scheme", text: $scheme)
                    }
                }
                GridRow {
                    Text("应用标识")
                    TextField("留空以保留原 Bundle ID", text: $bundle)
                }
            }
            Text("仅导入你有权签名的未加密真机包。含扩展、共享钥匙串或特殊权限的包可能无法使用个人团队。更改标识会创建独立副本。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if project {
                Text("Xcode 会执行项目内的构建脚本，仅选择可信项目。续签时沿用首次构建的版本。").foregroundStyle(.orange).fixedSize(
                    horizontal: false, vertical: true)
            }
            Toggle("确认来源可信，允许在所选设备安装或覆盖同标识应用", isOn: $consent)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).glassAction()
                Button("导入并安装") {
                    let args = ["import", file.path, selected, team, bundle, scheme]
                    dismiss()
                    model.run(args)
                }.keyboardShortcut(.defaultAction).glassAction(prominent: true).disabled(!valid)
            }
        }.padding(24).frame(width: 488)
            .onAppear {
                selected = model.slotDevice?.id ?? ""
                team = model.entry?.team ?? model.db.records.first?.team ?? model.db.teams.first ?? ""
                scheme = file.deletingPathExtension().lastPathComponent
            }
            .onChange(of: model.db.devices) { _, list in if selected.isEmpty { selected = list.first?.id ?? "" } }
            .onChange(of: selected) { _, id in
                if let device = model.db.devices.first(where: { $0.id == id }),
                    model.db.slotScans?[device.udid]?.isCurrent(at: Date()) != true
                {
                    model.run(["slots", id])
                }
            }
            .onChange(of: model.db.teams) { _, teams in if team.isEmpty { team = teams.first ?? "" } }
    }
}
