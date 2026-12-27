import CryptoKit
import Foundation
import NativeSupport
import RenewCore

struct ProfileCandidate {
    var team: String
    var uuid: String
    var date: Date
    var personal: Bool
}
private func candidates(for device: Device, apps: [DeviceApp]) -> [String: [ProfileCandidate]] {
    var result = [String: [ProfileCandidate]]()
    let available = Set(apps.map(\.bundle))
    for url in (try? fm.contentsOfDirectory(at: profileCache, includingPropertiesForKeys: nil)) ?? []
    where url.pathExtension == "mobileprovision" {
        guard let info = try? profile(url, verified: false),
            let team = (info["TeamIdentifier"] as? [String])?.first, validTeam(team),
            let identifier = (info["Entitlements"] as? JSON)?["application-identifier"] as? String,
            identifier.hasPrefix(team + "."),
            let expiry = info["ExpirationDate"] as? Date, expiry > Date(),
            let issued = info["CreationDate"] as? Date, let uuid = info["UUID"] as? String
        else { continue }
        let bundle = String(identifier.dropFirst(team.count + 1))
        guard available.contains(bundle), matches(info, team: team, bundle: bundle, device: device) else {
            continue
        }
        let personal = info["LocalProvision"] as? Bool ?? SlotSnapshot.sevenDays(from: issued, to: expiry)
        result[bundle, default: []].append(ProfileCandidate(team: team, uuid: uuid, date: issued, personal: personal))
    }
    return result
}

private func localIPA(_ dir: URL, lookingFor apps: [DeviceApp]) -> [String: [URL]] {
    var output = [String: [URL]]()
    guard !apps.isEmpty,
        let walker = fm.enumerator(
            at: dir, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles, .skipsPackageDescendants])
    else { return output }
    var count = 0
    for case let file as URL in walker where file.pathExtension.lowercased() == "ipa" {
        count += 1
        if count > 120 { return [:] }
        autoreleasepool {
            let dest = scratch.appendingPathComponent(UUID().uuidString)
            defer { try? fm.removeItem(at: dest) }
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                values.isRegularFile == true, values.isSymbolicLink != true,
                (try? makeDir(dest)) != nil, inspect_ipa(file.path, dest.path) == 0,
                let roots = try? fm.contentsOfDirectory(
                    at: dest.appendingPathComponent("Payload"), includingPropertiesForKeys: nil),
                roots.count == 1, let root = roots.first,
                let info = try? loadPlist(root.appendingPathComponent("Info.plist")),
                let candidate = apps.first(where: { $0.matchesInfo(info) }),
                let profile = try? profile(
                    root.appendingPathComponent("embedded.mobileprovision"), verified: false),
                let uuid = profile["UUID"] as? String, uuid == candidate.profileID
            else { return }
            output[candidate.id, default: []].append(file)
        }
    }
    return output
}

private func validate(_ payload: Payload, against app: DeviceApp) throws -> (Date, Date, [String]) {
    let url = payload.app.appendingPathComponent("embedded.mobileprovision")
    let meta = try profile(url)
    guard app.matchesInfo(payload.plist), let team = app.team, let profileID = app.profileID,
        meta["UUID"] as? String == profileID, UUID(uuidString: profileID) != nil,
        let issued = meta["CreationDate"] as? Date, let expires = meta["ExpirationDate"] as? Date,
        expires > Date(),
        matches(meta, team: team, bundle: app.bundle, device: app.device),
        fm.contentsEqual(
            atPath: url.path, andPath: profileCache.appendingPathComponent(profileID + ".mobileprovision").path)
    else { throw Failure("未匹配当前设备的同版本签名包。") }
    _ = try run(
        "/usr/bin/codesign", ["--verify", "--deep", "--strict", payload.app.path], "IPA 的签名未通过验证。", timeout: 90)
    let certPrefix = scratch.appendingPathComponent(UUID().uuidString).path
    _ = try run(
        "/usr/bin/codesign", ["-d", "--extract-certificates=" + certPrefix, payload.app.path], "无法读取 IPA 证书。")
    let cert = try Data(contentsOf: URL(fileURLWithPath: certPrefix + "0"))
    let fingerprint = Insecure.SHA1.hash(data: cert).map { String(format: "%02X", $0) }.joined()
    let identities = try run(
        "/usr/bin/security", ["find-identity", "-v", "-p", "codesigning"], "请先在 Xcode 配置签名身份。")
    guard (meta["DeveloperCertificates"] as? [Data])?.contains(cert) == true,
        String(decoding: identities, as: UTF8.self).contains(fingerprint)
    else { throw Failure("本机缺少与该包匹配的开发签名身份。") }
    let rights = try entitlements(payload.app)
    let old = rights["keychain-access-groups"] as? [String] ?? []
    let allowed = (meta["Entitlements"] as? JSON)?["keychain-access-groups"] as? [String] ?? []
    guard rights["application-identifier"] as? String == team + "." + app.bundle,
        rights["com.apple.developer.team-identifier"] as? String == team,
        rights["get-task-allow"] as? Bool == true,
        allowedExistingGroups(old, team: team, bundle: app.bundle, authorized: allowed)
    else { throw Failure("签名权限不匹配，未加入。") }
    _ = try signingPlan(payload, team: team, retained: old)
    return (issued, expires, old)
}

// Existing installation only. This path must never call install, renew, or uninstall.
func enroll(_ app: DeviceApp, source: URL) throws {
    guard !library.isManaged(app), let team = app.team else { throw Failure("应用已在管理中，或未找到开发团队。") }
    progress("核验 \(app.name) 的本机安装包")
    let base = scratch.appendingPathComponent(UUID().uuidString)
    try makeDir(base)
    defer { try? fm.removeItem(at: base) }
    let copy = base.appendingPathComponent("Original.ipa")
    try fm.copyItem(at: source, to: copy)
    let payload = try Payload(copy)
    defer { try? fm.removeItem(at: payload.app.deletingLastPathComponent().deletingLastPathComponent()) }
    let (created, expires, groups) = try validate(payload, against: app)
    var item = Record(
        name: app.name, bundle: app.bundle, version: app.version, build: app.build, team: team,
        device: app.device, issued: created, expiration: expires, digest: try digest(copy))
    item.retainedGroups = groups
    let current = try installed(app.device, app.bundle)
    try verifyVersion(item, current)
    guard current?["builtByDeveloper"] as? Bool == true else { throw Failure("无法确认设备上的开发包，未加入。") }
    let destination = item.source.deletingLastPathComponent()
    try makeDir(destination)
    do {
        try fm.moveItem(at: copy, to: item.source)
        payload.saveIcon(to: item.icon)
        var updated = library
        updated.records.append(item)
        updated.excluded?.remove(app.id)
        updated.live[app.device.id] = Date()
        updated.log("已识别并加入 \(item.name) · \(item.version) (\(item.build))，未重装设备应用。", 1)
        try updated.save()
        library = updated
    } catch {
        try? fm.removeItem(at: destination)
        throw error
    }
}

private func readLaraXattrs(for device: Device, apps: [DeviceApp]) -> [String: XattrStatus]? {
    guard library.bypass(for: device) != nil else { return nil }
    let tools = apps.filter {
        $0.device.udid == device.udid && $0.containerAccessible != false
            && BypassState.isBypassTool(bundle: $0.bundle, name: $0.name)
    }
    guard !tools.isEmpty else { return nil }
    var merged = [String: XattrStatus]()
    var readAny = false
    for toolApp in tools {
        let dest = scratch.appendingPathComponent("lara-\(UUID().uuidString).log")
        defer { try? fm.removeItem(at: dest) }
        guard (try? run(
            "/usr/bin/xcrun",
            [
                "devicectl", "device", "copy", "from",
                "--device", device.id,
                "--domain-type", "appDataContainer",
                "--domain-identifier", toolApp.bundle,
                "--source", "Documents/lara.log",
                "--destination", dest.path,
                "--timeout", "10",
            ],
            "无法读取 lara 日志。", timeout: 15)) != nil,
            let handle = try? FileHandle(forReadingFrom: dest)
        else { continue }
        defer { try? handle.close() }
        // Read at most the trailing 512 KiB so memory stays well inside the worker budget.
        let end = (try? handle.seekToEnd()) ?? 0
        if end > 512 * 1024 { try? handle.seek(toOffset: end - 512 * 1024) } else { try? handle.seek(toOffset: 0) }
        let data = (try? handle.readToEnd()) ?? Data()
        let parsed = BypassState.parseLaraLog(String(decoding: data, as: UTF8.self))
        merged.merge(parsed) { _, newer in newer }
        readAny = true
    }
    return readAny ? merged : nil
}

@discardableResult
func runRemoteBypass(for device: Device) throws -> String {
    try online(device)
    if library.bypassTool(for: device) == nil {
        _ = try? readInventory(device)
    }
    guard let toolApp = library.bypassTool(for: device) else {
        throw Failure("未在 \(device.name) 上找到可访问的 lara-f2，请先安装支持 -3appbypass 的版本。")
    }
    progress("正在隔空唤醒 \(toolApp.name) 移除 \(device.name) 的 xattr")
    let rawOutput = try run(
        "/usr/bin/xcrun",
        [
            "devicectl", "device", "process", "launch",
            "--console", "--terminate-existing",
            "--device", device.id,
            "--timeout", "65",
            "--", toolApp.bundle, "-3appbypass",
        ],
        "隔空移除 xattr 未完成，请确认 \(device.name) 已亮屏解锁且已安装支持 -3appbypass 的 lara-f2。",
        timeout: 80)
    let text = String(decoding: rawOutput, as: UTF8.self)
    guard text.contains("[3appbypass] done") else {
        throw Failure("设备上的 \(toolApp.name) 未返回隔空绕过完成标记，请确认已安装支持 -3appbypass 的版本。")
    }
    if library.bypass(for: device) == nil {
        library.setBypass(true, for: device.udid)
    }
    _ = try? readInventory(device)
    if let state = library.bypass(for: device), !state.needsBypass {
        library.log("已隔空通过 \(toolApp.name) 移除 \(device.name) 上的 xattr 标记。", 1)
        return "已完成隔空移除，\(device.name) 的 xattr 状态已更新"
    }
    throw Failure("隔空执行已结束，但仍有应用的 xattr 未确认移除，请查看槽位详情或稍后重试。")
}

// Reading slot usage never enrolls an app or walks a trusted folder.
@discardableResult
func readInventory(_ device: Device) throws -> [DeviceApp] {
    progress("读取 \(device.name) 上的开发签名应用")
    let info = try tool(
        ["device", "info", "apps", "--device", device.id, "--no-include-default-apps"], "无法读取手机上的开发包，请解锁并重新连接。",
        timeout: 20)
    guard let list = info["apps"] as? [JSON] else { throw Failure("设备没有返回应用列表。") }
    var seen = Set<String>()
    var incomplete = false
    var apps = list.compactMap { row -> DeviceApp? in
        if let app = DeviceApp(device: device, app: row) { return app }
        if row["defaultApp"] as? Bool != true && row["appClip"] as? Bool != true
            && row["builtByDeveloper"] as? Bool != false {
            incomplete = true
        }
        return nil
    }.filter { seen.insert($0.id).inserted }
    let local = candidates(for: device, apps: apps)
    for i in apps.indices {
        guard let choices = local[apps[i].bundle], Set(choices.map(\.team)).count == 1,
            let match = choices.max(by: { $0.date < $1.date })
        else { continue }
        apps[i].team = match.team
        apps[i].profileID = match.uuid
        apps[i].personalProfile = match.personal
    }
    progress("核对 \(device.name) 的个人签名槽位")
    let profiles = apps.isEmpty ? nil : try? tool(
        ["device", "profile", "list", "--type", "provisioning", "--device", device.id],
        "无法获取设备描述文件。", timeout: 12)
    let scan = SlotSnapshot(
        device: device, apps: apps, profiles: profiles, records: library.records, now: Date(),
        incompleteInventory: incomplete)
    library.storeSlots(scan, for: device)
    let observedXattrs = readLaraXattrs(for: device, apps: apps)
    library.reconcileBypassXattrs(
        for: device, apps: apps, observedByPath: observedXattrs, occupants: scan.occupants, at: scan.scanned)
    library.live[device.id] = scan.scanned
    library.discovered = (library.discovered ?? []).filter { $0.device.udid != device.udid } + apps
    return apps
}

func discover(_ device: Device, additionalDirectory: URL? = nil) throws {
    var apps = try readInventory(device)
    var folders = Set(library.trustedFolders ?? [])
    if let additionalDirectory { folders.insert(additionalDirectory.path) }
    let pending = apps.filter { $0.canAutoAdd(to: library) }
    var hits = [String: [URL]]()
    if !pending.isEmpty {
        for folder in folders {
            let files = localIPA(URL(fileURLWithPath: folder), lookingFor: pending)
            hits.merge(files, uniquingKeysWith: +)
        }
    }
    for i in apps.indices where apps[i].canAutoAdd(to: library) {
        let files = hits[apps[i].id] ?? []
        if files.count > 1 {
            apps[i].note = "匹配到多份安装包，请手动选择。"
            continue
        }
        guard let file = files.first else { continue }
        do { try enroll(apps[i], source: file) } catch {
            let reason = (error as? Failure)?.text ?? "安装包校验失败。"
            apps[i].note = reason
            library.log(apps[i].name + " · " + reason, 2)
        }
    }
    library.discovered = (library.discovered ?? []).filter { $0.device.udid != device.udid } + apps
}
