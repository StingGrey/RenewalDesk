import Foundation
import NativeSupport
import RenewCore

var library = Library()
let args = Array(CommandLine.arguments.dropFirst())
let op = args.first ?? "check"
func arg(_ index: Int) -> String { args.indices.contains(index) ? args[index] : "" }
let gate = folder.appendingPathComponent("worker.lock")

func scan() throws {
    progress("正在检查配对设备")
    do {
        library.devices = try allDevices()
    } catch {
        for d in library.devices + library.records.map(\.device) { library.disconnected(d) }
        try? library.save()
        throw error
    }
    library.teams = teamList()
    for i in library.records.indices {
        if let current = library.devices.first(where: { $0.udid == library.records[i].device.udid }) {
            library.records[i].device = current
        }
    }
    let known = Set(library.records.map { $0.device.id })
    for old in library.records where !library.devices.contains(where: { $0.udid == old.device.udid }) {
        library.disconnected(old.device)
    }
    for d in library.devices where known.contains(d.id) || library.devices.count == 1 {
        library.slotScans?[d.udid]?.outdated = true
        do {
            try online(d)
            library.live[d.id] = Date()
            do { try discover(d) } catch { library.log(d.name + " · 暂时无法读取开发签名应用。", 2) }
        } catch { library.disconnected(d) }
    }
    library.checked = Date()
}

func verifyVersion(_ record: Record, _ state: JSON?) throws {
    guard let app = state else { throw Failure("设备上找不到该应用。为避免恢复已主动删除的应用，请在管理窗口重新导入。") }
    guard app["version"] as? String == record.version && app["bundleVersion"] as? String == record.build else {
        throw Failure("手机上的版本已改变，未执行覆盖。请重新导入当前版本。")
    }
}

func deploy(_ payload: Payload, _ item: inout Record, renew: Bool) throws {
    progress("正在检查 \(item.device.name)")
    try online(item.device)
    library.live[item.device.id] = Date()
    let existing = try installed(item.device, item.bundle)
    if renew {
        try verifyVersion(item, existing)
    } else if let existing {
        guard existing["builtByDeveloper"] as? Bool == true else { throw Failure("已有其他渠道安装的同名应用，请为副本使用独立的包名。") }
        if let old = existing["version"] as? String,
            old.compare(item.version, options: .numeric) == .orderedDescending
        {
            throw Failure("设备上的应用更新，已停止降级。")
        }
    }
    let (issued, expires) = try sign(payload, record: item, after: renew ? item.expiration : nil)
    try recoverProfiles()
    if renew {
        try verifyVersion(item, try installed(item.device, item.bundle))
    }
    progress("正在安装到 \(item.device.name)")
    let result: JSON
    do {
        result = try tool(
            ["device", "install", "app", "--device", item.device.id, payload.app.path],
            "安装未完成。请检查设备是否解锁、签名是否受信任及剩余空间。", timeout: 170)
    } catch {
        if (error as? Failure)?.text == threeAppLimitMessage, library.bypass(for: item.device) != nil {
            library.markBypassFull(for: item.device)
            try? library.save()
            throw Failure("设备已达本轮 3 个未绕过应用上限。请在手机打开 lara-f2 执行一次 3 App Bypass，再点「已完成绕过」继续。")
        }
        throw error
    }
    guard
        (result["installedApplications"] as? [JSON])?.contains(where: { $0["bundleID"] as? String == item.bundle })
            == true
    else {
        throw Failure("未收到安装成功的确认。")
    }
    progress("正在回读安装结果")
    try verifyVersion(item, try installed(item.device, item.bundle))
    item.issued = issued
    item.expiration = expires
    item.lastSuccess = Date()
    item.lastError = nil
    item.retry = nil
    library.noteBypassInstall(bundle: item.bundle, for: item.device)
    library.slotScans?[item.device.udid]?.outdated = true
}
func renew(_ i: Int) throws {
    var item = library.records[i]
    let name = item.name
    do {
        progress("正在检查 \(name) 的原始归档")
        guard try digest(item.source) == item.digest else { throw Failure("本机归档已变化，请重新导入。") }
        let data = try Payload(item.source)
        guard data.version == item.version && data.build == item.build else { throw Failure("归档与记录不匹配。") }
        try deploy(data, &item, renew: true)
        library.records[i] = item
        library.checked = Date()
        library.log("\(name) 续签成功，有效期至 \(formatted(item.expiration,year:true))", 1)
        try library.save()
        // Commit the verified install before any optional inventory query.
        _ = try? readInventory(item.device)
    } catch {
        let msg = (error as? Failure)?.text ?? "本机归档不可用，请重新导入。"
        item.lastError = msg
        item.retry = Date().addingTimeInterval(msg.contains("原有效期") ? 6 * 3600 : 3600)
        if msg.contains("连不上") { library.disconnected(item.device) }
        library.records[i] = item
        library.log("\(name) · \(msg)", 2)
        try library.save()
        throw Failure(msg)
    }
}
func importApp(adopt: Bool) throws {
    let source = URL(fileURLWithPath: arg(1))
    let target = arg(2)
    let team = arg(3)
    guard validTeam(team) else { throw Failure("请检查 10 位 Apple 开发团队标识。") }
    guard let device = try allDevices().first(where: { $0.id == target }) else { throw Failure("没有找到这台已配对的设备。") }
    let ipa = try sourceArchive(source, scheme: arg(5))
    progress("正在导入应用归档")
    let copy = scratch.appendingPathComponent("Import.ipa")
    try fm.copyItem(at: ipa, to: copy)
    let hash = try digest(copy)
    let payload = try Payload(copy)
    let bundle = arg(4).isEmpty ? payload.bundle : arg(4)
    guard legalBundle(bundle) else { throw Failure("应用标识需要是有效的反向域名。") }
    let previous = library.records.first { $0.device.udid == device.udid && $0.bundle == bundle }
    guard previous == nil || previous?.team == team else { throw Failure("该应用正由另一团队管理。") }
    var item = Record(
        name: payload.name, bundle: bundle, version: payload.version, build: payload.build, team: team,
        device: device, issued: .distantPast, expiration: .distantPast, digest: hash)
    let dir = item.source.deletingLastPathComponent()
    var committed = false
    defer { if !committed { try? fm.removeItem(at: dir) } }
    try makeDir(dir)
    try fm.moveItem(at: copy, to: item.source)
    payload.saveIcon(to: item.icon)
    if adopt {
        guard previous == nil, bundle == payload.bundle else { throw Failure("该应用已经在管理列表内。") }
        let meta = try profile(payload.app.appendingPathComponent("embedded.mobileprovision"))
        guard matches(meta, team: team, bundle: bundle, device: device),
            let issued = meta["CreationDate"] as? Date,
            let expires = meta["ExpirationDate"] as? Date
        else { throw Failure("签名与目标设备不匹配。") }
        _ = try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", payload.app.path], "源 IPA 签名无效。")
        try online(device)
        try verifyVersion(item, try installed(device, bundle))
        item.issued = issued
        item.expiration = expires
        library.live[device.id] = Date()
    } else {
        try deploy(payload, &item, renew: false)
    }
    library.records.removeAll { $0.device.udid == device.udid && $0.bundle == bundle }
    library.records.append(item)
    library.excluded?.remove(item.device.udid + "|" + item.bundle)
    let action = adopt ? "已接管当前安装" : "已签名并安装"
    library.log("\(item.name) · \(action)，有效期至 \(formatted(item.expiration,year:true))", 1)
    library.next = Date().addingTimeInterval(Double(library.hours) * 3600)
    library.checked = Date()
    try library.save()
    committed = true
    if let previous { try? fm.removeItem(at: previous.source.deletingLastPathComponent()) }
    _ = try? readInventory(item.device)
}

func perform() throws -> String {
    switch op {
    case "discover", "trust", "slots":
        guard let device = try allDevices().first(where: { $0.id == arg(1) }) else {
            throw Failure("找不到该设备，请先完成配对。")
        }
        try online(device)
        if op == "slots" {
            try readInventory(device)
            return "已刷新签名槽位"
        }
        let directory = arg(2).isEmpty ? nil : URL(fileURLWithPath: arg(2), isDirectory: true)
        if op == "trust", let dir = directory {
            guard (try dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                throw Failure("请选择一个有效的文件夹。")
            }
            library.trustedFolders = Array(Set((library.trustedFolders ?? []) + [dir.path])).sorted()
        }
        let before = library.records.count
        try discover(device, additionalDirectory: directory)
        library.checked = Date()
        let total = library.records.count - before
        return total == 0 ? "已检查设备应用" : "已自动加入 " + String(total) + " 个应用，未重装"
    case "untrust":
        library.trustedFolders?.removeAll { $0 == arg(1) }
        return "已停止匹配此目录"
    case "link":
        guard let match = library.discovered?.first(where: { $0.id == arg(1) }), !arg(2).isEmpty else {
            throw Failure("请先扫描设备。")
        }
        try online(match.device)
        try enroll(match, source: URL(fileURLWithPath: arg(2)))
        return "已加入自动续签，未重装"
    case "scan":
        try scan()
        return "已检查配对设备"
    case "check", "scheduled":
        let force = op == "check"
        guard force || library.needsCheck(Date()) else { return "无需续签" }
        if force {
            try scan()
        } else if library.trustedFolders?.isEmpty == false {
            do { try scan() } catch { library.log("本轮设备扫描失败，继续检查现有签名。", 2) }
        }
        let now = Date()
        library.checked = now
        library.next = now.addingTimeInterval(Double(library.hours) * 3600)
        let rawDue = library.records.indices.filter {
            library.auto && library.records[$0].shouldRenew(at: now, days: library.days)
        }
        if rawDue.isEmpty {
            if force { library.log("检查完成，当前没有需要自动续签的应用。") }
            return "检查完成，暂无待续签应用"
        }
        // On bypass-enabled devices, renew bypass tools (e.g. lara-f2) first so they stay
        // runnable when the 3-app batch fills up, then order by earliest expiration.
        let due = rawDue.sorted { a, b in
            let ra = library.records[a], rb = library.records[b]
            let ba = library.bypass(for: ra.device) != nil && BypassState.isBypassTool(bundle: ra.bundle, name: ra.name)
            let bb = library.bypass(for: rb.device) != nil && BypassState.isBypassTool(bundle: rb.bundle, name: rb.name)
            if ba != bb { return ba }
            return ra.expiration < rb.expiration
        }
        var failed = 0
        var pausedForBypass = 0
        var pausedDevices = [String]()
        var attemptedRemoteBypass = Set<String>()
        for index in due {
            let item = library.records[index]
            if let bypass = library.bypass(for: item.device), bypass.wouldExceedBatch(installing: item.bundle) {
                var clearedRemotely = false
                if !attemptedRemoteBypass.contains(item.device.udid), library.bypassTool(for: item.device) != nil {
                    attemptedRemoteBypass.insert(item.device.udid)
                    if (try? runRemoteBypass(for: item.device)) != nil,
                        library.bypass(for: item.device)?.wouldExceedBatch(installing: item.bundle) != true
                    {
                        clearedRemotely = true
                    }
                }
                if !clearedRemotely {
                    pausedForBypass += 1
                    if !pausedDevices.contains(item.device.name) { pausedDevices.append(item.device.name) }
                    library.records[index].lastError = "等待在手机执行 3 App Bypass 后继续续签。"
                    library.records[index].retry = Date().addingTimeInterval(3600)
                    continue
                }
            }
            do { try renew(index) } catch { failed += 1 }
        }
        if pausedForBypass > 0 {
            let names = pausedDevices.joined(separator: "、")
            library.log(
                "已达本轮 3 个未绕过应用上限，其余 \(pausedForBypass) 个应用等待在 \(names) 执行 lara-f2 的 3 App Bypass 后继续。", 2)
            try library.save()
        }
        if failed > 0 && pausedForBypass > 0 {
            throw Failure("\(failed) 个应用失败，另有 \(pausedForBypass) 个等待手机执行 3 App Bypass。")
        }
        if failed > 0 { throw Failure("\(failed) 个应用未完成，已安排重试。") }
        if pausedForBypass > 0 {
            let done = due.count - pausedForBypass
            return done > 0
                ? "已续签 \(done) 个，其余 \(pausedForBypass) 个待手机执行 3 App Bypass"
                : "请在手机执行 3 App Bypass 并确认后再续签剩余 \(pausedForBypass) 个应用"
        }
        return "已完成 \(due.count) 个应用的续签"
    case "adopt", "import":
        try importApp(adopt: op == "adopt")
        return op == "adopt" ? "已加入续签列表" : "已安装并加入续签列表"
    case "renew", "toggle", "remove":
        guard let i = library.records.firstIndex(where: { $0.id == arg(1) }) else { throw Failure("请选择列表里的应用。") }
        if op == "renew" {
            try renew(i)
            return "续签成功，设备版本已核对"
        }
        if op == "toggle" {
            library.records[i].enabled.toggle()
            if library.records[i].enabled { library.next = Date() }
            return "已更改自动续签状态"
        }
        let item = library.records.remove(at: i)
        library.excluded = (library.excluded ?? []).union([item.device.udid + "|" + item.bundle])
        library.log("\(item.name) 已移出管理，设备上的应用未删除。")
        try library.save()
        try? fm.removeItem(at: item.source.deletingLastPathComponent())
        return "已移出管理"
    case "bypass-toggle":
        let udid = arg(1)
        let enabled = arg(2) == "1"
        guard !udid.isEmpty else { throw Failure("缺少设备标识。") }
        let device =
            library.devices.first(where: { $0.udid == udid })
            ?? library.records.first(where: { $0.device.udid == udid })?.device
        let name = device?.name ?? "所选设备"
        library.setBypass(enabled, for: udid)
        if enabled, let device, library.isLive(device) {
            _ = try? readInventory(device)
        }
        library.log(enabled ? "已为 \(name) 开启 3 App Bypass 兼容模式。" : "已为 \(name) 关闭 3 App Bypass 兼容模式。")
        return enabled ? "已开启 3 App Bypass 兼容模式" : "已关闭 3 App Bypass 兼容模式"
    case "bypass-confirm":
        let udid = arg(1)
        guard !udid.isEmpty else { throw Failure("缺少设备标识。") }
        let name =
            library.devices.first(where: { $0.udid == udid })?.name
            ?? library.records.first(where: { $0.device.udid == udid })?.device.name ?? "所选设备"
        library.confirmBypass(for: udid)
        library.log("已确认 \(name) 完成 3 App Bypass，本轮 3 个安装/续签名额已重置。", 1)
        return "已确认完成绕过，可继续安装或续签"
    case "bypass-run":
        guard let device = try allDevices().first(where: { $0.id == arg(1) || $0.udid == arg(1) }) else {
            throw Failure("找不到该设备，请先完成配对。")
        }
        return try runRemoteBypass(for: device)
    case "settings":
        guard let days = Int(arg(2)), (1...5).contains(days), let hours = Int(arg(3)),
            [1, 3, 6, 12, 24].contains(hours)
        else { throw Failure("检查策略不正确。") }
        library.auto = arg(1) == "1"
        library.days = days
        library.hours = hours
        library.next = Date()
        library.log(library.auto ? "自动续签已开启，提前 \(days) 天，每 \(hours) 小时检查。" : "自动续签已暂停。")
        return "已保存设置"
    case "clear":
        library.events = []
        return "日志已清空"
    case "inspect":
        let p = try Payload(URL(fileURLWithPath: arg(1)))
        print("已识别 \(p.name) · \(p.version) (\(p.build))")
        return "归档检查通过"
    default: throw Failure("未知任务。")
    }
}

func execute() throws {
    umask(0o077)
    try makeDir(folder)
    let fd = open(gate.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
    guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure("已有任务在运行，请稍后重试。") }
    defer {
        flock(fd, LOCK_UN)
        close(fd)
    }
    do {
        if fm.fileExists(atPath: scratch.path) { try fm.removeItem(at: scratch) }
        try makeDir(scratch)
        defer { try? fm.removeItem(at: scratch) }
        try recoverProfiles()
        library = try Library.read()
        let result = try perform()
        if op != "inspect" { try library.save() }
        try write(Job(result, busy: false), to: jobURL)
        print(result)
    } catch {
        let msg = (error as? Failure)?.text ?? "无法完成本机文件操作，请检查访问权限或重新导入。"
        if ["slots", "discover", "trust"].contains(op), var state = try? Library.read() {
            for device in state.devices + state.records.map(\.device) where device.id == arg(1) {
                state.disconnected(device)
            }
            try? state.save()
        }
        if op == "import", var state = try? Library.read() {
            state.log("导入失败 · " + msg, 2)
            try? state.save()
        }
        try? write(Job(msg, busy: false, failure: true), to: jobURL)
        throw Failure(msg)
    }
}
do { try execute() } catch {
    print(error.localizedDescription)
    exit(1)
}
