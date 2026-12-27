import CryptoKit
import Foundation
import NativeSupport
import RenewCore
import Security

let scratch = folder.appendingPathComponent("Job")
let profileCache = fm.homeDirectoryForCurrentUser.appendingPathComponent(
    "Library/Developer/Xcode/UserData/Provisioning Profiles")
let held = folder.appendingPathComponent("ProfileBackup")
let threeAppLimitMessage = "已达到每台设备 3 个免费应用上限。若已使用 lara-f2，请在手机执行 3 App Bypass 并在槽位面板开启兼容模式。"
func progress(_ msg: String) {
    try? write(Job(msg), to: jobURL)
    print(msg)
}

func run(_ path: String, _ args: [String], _ message: String, timeout: Double = 40, maxSize: Int = 1_000_000)
    throws -> Data
{
    guard megabytes() < 72 else { throw Failure("已达到任务内存上限，本次暂停。") }
    let target = scratch.appendingPathComponent(UUID().uuidString)
    guard fm.createFile(atPath: target.path, contents: nil) else { throw Failure("无法创建临时文件，请检查磁盘空间。") }
    let handle = try FileHandle(forUpdating: target)
    defer {
        try? handle.close()
        try? fm.removeItem(at: target)
    }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: path)
    task.arguments = args
    task.standardInput = FileHandle.nullDevice
    task.standardOutput = handle
    task.standardError = handle
    task.currentDirectoryURL = scratch
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
    env["LC_ALL"] = "en_US.UTF-8"
    env["GIT_TERMINAL_PROMPT"] = "0"
    task.environment = env
    let done = DispatchSemaphore(value: 0)
    task.terminationHandler = { _ in done.signal() }
    try task.run()
    let deadline = Date().addingTimeInterval(timeout)
    while done.wait(timeout: .now() + 1) == .timedOut {
        if Date() > deadline || megabytes() > 72 || (try? handle.offset()) ?? 0 > 64 * 1024 * 1024 {
            if task.isRunning { task.terminate() }
            if done.wait(timeout: .now() + 3) == .timedOut && task.isRunning {
                kill(task.processIdentifier, SIGKILL)
            }
            throw Failure("任务超时或达到资源上限，已停止。可稍后重试。")
        }
    }
    let size = try handle.seekToEnd()
    try handle.seek(toOffset: size > maxSize ? size - UInt64(maxSize) : 0)
    let data = try handle.readToEnd() ?? Data()
    guard task.terminationStatus == 0 else {
        let text = String(decoding: data, as: UTF8.self).lowercased()
        if text.contains("is locked") || text.contains("passcode")
            || text.contains("fbsopenapplicationserviceerrordomain")
            || (text.contains("locked") && text.contains("unlock"))
        {
            throw Failure("设备已锁定，请解锁后重试。")
        }
        if text.contains("cannot be registered")
            || text.contains("not available") && text.contains("bundle identifier")
        {
            throw Failure("应用标识已被占用，可在导入时为自用副本设置独立的包名。")
        }
        if text.contains("maximum number") || text.contains("maximum app") || text.contains("0xe8008029") {
            if text.contains("app id") || text.contains("10 app") {
                throw Failure("已达到免费账号 7 天 10 个 App ID 限额，请等待旧 App ID 过期后再试。")
            }
            throw Failure(threeAppLimitMessage)
        }
        if text.contains("no accounts") || text.contains("session has expired") || text.contains("log in again") {
            throw Failure("请在 Xcode 的 Apple Accounts 里重新登录后再试。")
        }
        if text.contains("application-identifier entitlement") { throw Failure("手机上的版本与当前签名不兼容，已保留原应用。") }
        if text.contains("does not contain a scheme") { throw Failure("请填入项目中用于真机构建的共享 Scheme 名称。") }
        throw Failure(message)
    }
    return data
}
func tool(_ args: [String], _ message: String, timeout: Double = 24) throws -> JSON {
    let file = scratch.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: file) }
    _ = try run(
        "/usr/bin/xcrun", ["devicectl"] + args + ["--timeout", String(Int(timeout)), "--json-output", file.path],
        message, timeout: timeout + 10)
    guard (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) < 6_000_000,
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? JSON,
        let result = root["result"] as? JSON
    else { throw Failure(message) }
    return result
}
func parseDevice(_ obj: JSON) -> Device? {
    let props = obj["properties"] as? JSON
    let hardware = props?["hardware"] as? JSON ?? obj["hardwareProperties"] as? JSON ?? [:]
    let software = props?["software"] as? JSON ?? obj["deviceProperties"] as? JSON ?? [:]
    let conn = props?["connection"] as? JSON ?? obj["connectionProperties"] as? JSON ?? [:]
    guard let id = obj["identifier"] as? String, let udid = hardware["udid"] as? String,
        hardware["reality"] as? String == "physical", conn["pairingState"] as? String == "paired",
        ["iPhone", "iPad"].contains(hardware["deviceType"] as? String ?? "")
    else { return nil }
    let version =
        software["osVersionNumber"] as? String ?? (software["osVersionNumber"] as? JSON)?["stringValue"] as? String
        ?? ""
    return Device(id: id, udid: udid, name: hardware["marketingName"] as? String ?? "iOS 设备", os: version)
}
func allDevices() throws -> [Device] {
    let obj = try tool(["list", "devices"], "Xcode 未能列出设备，请检查命令行工具。")
    return (obj["devices"] as? [JSON] ?? []).compactMap(parseDevice)
}
func online(_ device: Device) throws {
    let err = "连不上 \(device.name)，请接入同一局域网或使用 USB。"
    let details = try tool(["device", "info", "details", "--device", device.id], err, timeout: 14)
    guard let found = parseDevice(details), found.udid == device.udid else { throw Failure(err) }
    let state = (details["properties"] as? JSON)?["state"] as? JSON ?? details["deviceProperties"] as? JSON
    if state?["developerModeStatus"] as? String == "disabled" { throw Failure("请先在 \(device.name) 上开启开发者模式。") }
}
func installed(_ device: Device, _ bundle: String) throws -> JSON? {
    let reply = try tool(
        ["device", "info", "apps", "--device", device.id, "--bundle-id", bundle, "--include-all-apps"],
        "无法读取设备上的应用版本。")
    guard let apps = reply["apps"] as? [JSON] else { throw Failure("设备未返回应用清单。") }
    return apps.first { $0["bundleIdentifier"] as? String == bundle }
}
func digest(_ file: URL) throws -> String {
    let fd = open(file.path, O_RDONLY | O_NOFOLLOW)
    guard fd >= 0 else { throw Failure("无法打开本机归档。") }
    defer { close(fd) }
    var hash = SHA256()
    var chunk = [UInt8](repeating: 0, count: 256 * 1024)
    try chunk.withUnsafeMutableBytes { bytes in
        while true {
            let count = Darwin.read(fd, bytes.baseAddress, bytes.count)
            if count == 0 { break }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw Failure("归档读取中断。") }
            hash.update(bufferPointer: UnsafeRawBufferPointer(start: bytes.baseAddress, count: count))
        }
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
}
func profile(_ url: URL, verified: Bool = true) throws -> JSON {
    let data: Data
    if verified {
        data = try run("/usr/bin/security", ["cms", "-D", "-i", url.path], "无法验证 Apple 描述文件。")
    } else {
        guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) < 3_000_000 else {
            throw Failure("描述文件过大。")
        }
        let source = try Data(contentsOf: url)
        guard let begin = source.range(of: Data("<?xml".utf8)),
            let end = source.range(of: Data("</plist>".utf8), in: begin.upperBound..<source.count)
        else { throw Failure("描述文件不完整。") }
        data = source.subdata(in: begin.lowerBound..<end.upperBound)
    }
    guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? JSON else {
        throw Failure("描述文件无法解析。")
    }
    return info
}
func matches(_ p: JSON, team: String, bundle: String, device: Device) -> Bool {
    (p["TeamIdentifier"] as? [String])?.contains(team) == true
        && (p["ProvisionedDevices"] as? [String])?.contains(device.udid) == true
        && (p["Entitlements"] as? JSON)?["application-identifier"] as? String == team + "." + bundle
        && (p["Entitlements"] as? JSON)?["get-task-allow"] as? Bool == true
}
func teamList() -> [String] {
    var result = Set<String>()
    let defaults = UserDefaults.standard.persistentDomain(forName: "com.apple.dt.Xcode")
    if let teams = defaults?["IDEProvisioningTeamByIdentifier"] as? JSON {
        for team in teams.keys where validTeam(team) { result.insert(team) }
    }
    for url in (try? fm.contentsOfDirectory(at: profileCache, includingPropertiesForKeys: nil)) ?? []
    where url.pathExtension == "mobileprovision" {
        guard let dict = try? profile(url, verified: false),
            (dict["Entitlements"] as? JSON)?["get-task-allow"] as? Bool == true,
            let team = (dict["TeamIdentifier"] as? [String])?.first, validTeam(team)
        else { continue }
        result.insert(team)
    }
    return result.sorted()
}
func validTeam(_ value: String) -> Bool { value.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil }

struct Payload {
    let app: URL
    let plist: JSON
    let name: String
    let bundle: String
    let version: String
    let build: String
    init(_ ipa: URL) throws {
        let parent = scratch.appendingPathComponent(UUID().uuidString)
        try makeDir(parent)
        guard unpack_ipa(ipa.path, parent.path) == 0 else { throw Failure("IPA 结构异常、含链接、超过 4 GB 或磁盘不足。") }
        let contents = try fm.contentsOfDirectory(
            at: parent.appendingPathComponent("Payload"), includingPropertiesForKeys: nil)
        let apps = contents.filter { $0.pathExtension == "app" }
        guard apps.count == 1 else { throw Failure("IPA 需要包含一个主应用。") }
        app = apps[0]
        let meta = try loadPlist(app.appendingPathComponent("Info.plist"))
        guard let bundle = meta["CFBundleIdentifier"] as? String, legalBundle(bundle),
            let executable = meta["CFBundleExecutable"] as? String, !executable.isEmpty, !executable.contains("/"),
            let version = meta["CFBundleShortVersionString"] as? String,
            let build = meta["CFBundleVersion"] as? String,
            (meta["CFBundleSupportedPlatforms"] as? [String] ?? ["iPhoneOS"]).contains("iPhoneOS")
        else {
            throw Failure("应用缺少完整的 iOS 版本信息，或来自模拟器。")
        }
        guard !fm.fileExists(atPath: app.appendingPathComponent("SC_Info").path) else {
            throw Failure("不支持受保护的商店安装包。请导入有权重签的开发构建。")
        }
        let binary = app.appendingPathComponent(executable)
        guard fm.fileExists(atPath: binary.path) else { throw Failure("缺少主程序。") }
        let arch = try run("/usr/bin/lipo", ["-archs", binary.path], "无法识别 iOS 主程序。")
        guard String(decoding: arch, as: UTF8.self).contains("arm64") else {
            throw Failure("需要支持 arm64 的 iOS 安装包。")
        }
        let header = try run("/usr/bin/otool", ["-l", binary.path], "无法读取 iOS 构建信息。")
        if String(decoding: header, as: UTF8.self).range(of: #"cryptid\s+[1-9]"#, options: .regularExpression)
            != nil
        {
            throw Failure("不支持受保护的商店安装包。")
        }
        self.bundle = bundle
        self.version = version
        self.build = build
        self.plist = meta
        name = String(
            (meta["CFBundleDisplayName"] as? String ?? meta["CFBundleName"] as? String ?? executable).prefix(60))
    }
    func saveIcon(to url: URL) {
        let files = (try? fm.contentsOfDirectory(at: app, includingPropertiesForKeys: nil)) ?? []
        if let icon = files.first(where: {
            $0.lastPathComponent.hasPrefix("AppIcon60") && $0.pathExtension == "png"
        }) ?? files.first(where: { $0.lastPathComponent.hasPrefix("AppIcon") && $0.pathExtension == "png" }),
            let count = try? icon.resourceValues(forKeys: [.fileSizeKey]).fileSize, count < 600_000
        {
            try? fm.copyItem(at: icon, to: url)
        }
    }
}

func sourceArchive(_ source: URL, scheme: String) throws -> URL {
    let kind = source.pathExtension.lowercased()
    if kind == "ipa" { return source }
    guard ["xcodeproj", "xcworkspace"].contains(kind), !scheme.isEmpty else { throw Failure("请选择 IPA 或填写构建方案。") }
    progress("正在构建所选项目")
    let build = scratch.appendingPathComponent("SourceBuild")
    let arg = kind == "xcworkspace" ? "-workspace" : "-project"
    _ = try run(
        "/usr/bin/xcodebuild",
        [
            arg, source.path, "-scheme", scheme, "-configuration", "Release", "-destination",
            "generic/platform=iOS", "-derivedDataPath", build.path, "-jobs", "1", "CODE_SIGNING_ALLOWED=NO",
            "build",
        ], "项目构建失败，请确认 Scheme 能在 Xcode 构建 Release 真机版本。", timeout: 900)
    let root = build.appendingPathComponent("Build/Products/Release-iphoneos")
    let apps = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter {
        $0.pathExtension == "app"
    }
    guard apps.count == 1 else { throw Failure("该构建方案没有生成唯一的 .app，请导出 IPA 再导入。") }
    let payload = scratch.appendingPathComponent("Payload")
    try makeDir(payload)
    try fm.moveItem(at: apps[0], to: payload.appendingPathComponent(apps[0].lastPathComponent))
    let result = scratch.appendingPathComponent("Project.ipa")
    _ = try run(
        "/usr/bin/ditto", ["-c", "-k", "--norsrc", "--noextattr", "--keepParent", payload.path, result.path],
        "项目归档失败。", timeout: 180)
    return result
}
