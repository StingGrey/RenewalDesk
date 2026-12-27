import CryptoKit
import Foundation
import RenewCore
import Security

// Only a fully matching, device-specific profile can be set aside. Restore it
// even when Xcode fails. The next launch also recovers from interrupted runs.
func recoverProfiles() throws {
    guard fm.fileExists(atPath: held.path) else { return }
    for file in try fm.contentsOfDirectory(at: held, includingPropertiesForKeys: nil)
    where file.pathExtension == "mobileprovision" {
        let dst = profileCache.appendingPathComponent(file.lastPathComponent)
        if !fm.fileExists(atPath: dst.path) {
            try fm.moveItem(at: file, to: dst)
        } else if fm.contentsEqual(atPath: file.path, andPath: dst.path) {
            try fm.removeItem(at: file)
        } else {
            throw Failure("Xcode 更改了同名文件。已保留旧描述文件备份，请在数据目录检查。")
        }
    }
}

func requestProfile(bundle: String, team: String, device: Device, after: Date?) throws -> (JSON, URL, String) {
    guard validTeam(team), legalBundle(bundle) else { throw Failure("团队或应用标识格式不正确。") }
    try makeDir(held)
    try makeDir(profileCache)
    try recoverProfiles()
    defer { try? recoverProfiles() }
    if after != nil {
        for file in try fm.contentsOfDirectory(at: profileCache, includingPropertiesForKeys: [.isSymbolicLinkKey])
        where file.pathExtension == "mobileprovision" {
            guard (try? file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                let meta = try? profile(file, verified: false),
                matches(meta, team: team, bundle: bundle, device: device),
                let uuid = meta["UUID"] as? String,
                file.deletingPathExtension().lastPathComponent.uppercased() == uuid.uppercased()
            else { continue }
            try fm.moveItem(at: file, to: held.appendingPathComponent(file.lastPathComponent))
        }
    }

    // Ask Xcode to provision an isolated empty target. Imported code is never run to obtain a profile.
    let root = scratch.appendingPathComponent(UUID().uuidString)
    let project = root.appendingPathComponent("RenewProfile.xcodeproj")
    try makeDir(project)
    try "int main(void){return 0;}\n".write(
        to: root.appendingPathComponent("main.c"), atomically: true, encoding: .utf8)
    let pbx = """
        // !$*UTF8*$!
        {
          archiveVersion = 1; classes = {}; objectVersion = 56; objects = {
            A00000000000000000000001 = {isa = PBXProject; attributes = { BuildIndependentTargetsInParallel = 1; }; buildConfigurationList = A00000000000000000000002; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; knownRegions = (en, Base,); mainGroup = A00000000000000000000003; productRefGroup = A00000000000000000000004; projectDirPath = ""; projectRoot = ""; targets = (A00000000000000000000005,); };
            A00000000000000000000002 = {isa = XCConfigurationList; buildConfigurations = (A00000000000000000000006,); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; };
            A00000000000000000000003 = {isa = PBXGroup; children = (A00000000000000000000004,A00000000000000000000007,); sourceTree = "<group>"; };
            A00000000000000000000004 = {isa = PBXGroup; children = (A00000000000000000000008,); name = Products; sourceTree = "<group>"; };
            A00000000000000000000005 = {isa = PBXNativeTarget; buildConfigurationList = A00000000000000000000009; buildPhases = (A0000000000000000000000A,); buildRules = (); dependencies = (); name = RenewProfile; productName = RenewProfile; productReference = A00000000000000000000008; productType = "com.apple.product-type.application"; };
            A00000000000000000000006 = {isa = XCBuildConfiguration; name = Release; buildSettings = { SDKROOT = iphoneos; IPHONEOS_DEPLOYMENT_TARGET = 17.0; TARGETED_DEVICE_FAMILY = "1,2"; SUPPORTED_PLATFORMS = iphoneos; }; };
            A00000000000000000000007 = {isa = PBXFileReference; lastKnownFileType = sourcecode.c.c; path = main.c; sourceTree = "<group>"; };
            A00000000000000000000008 = {isa = PBXFileReference; explicitFileType = wrapper.application; path = RenewProfile.app; sourceTree = BUILT_PRODUCTS_DIR; };
            A00000000000000000000009 = {isa = XCConfigurationList; buildConfigurations = (A0000000000000000000000B,); defaultConfigurationName = Release; };
            A0000000000000000000000A = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (A0000000000000000000000C,); runOnlyForDeploymentPostprocessing = 0; };
            A0000000000000000000000B = {isa = XCBuildConfiguration; name = Release; buildSettings = {PRODUCT_BUNDLE_IDENTIFIER = "\(bundle)"; PRODUCT_NAME = RenewProfile; GENERATE_INFOPLIST_FILE = YES; CODE_SIGN_STYLE = Automatic; DEVELOPMENT_TEAM = \(team); CURRENT_PROJECT_VERSION = 1; MARKETING_VERSION = 1.0; }; };
            A0000000000000000000000C = {isa = PBXBuildFile; fileRef = A00000000000000000000007; };
          }; rootObject = A00000000000000000000001;
        }
        """
    try pbx.write(to: project.appendingPathComponent("project.pbxproj"), atomically: true, encoding: .utf8)
    progress("正在向 Apple 申请描述文件")
    let derived = root.appendingPathComponent("Build")
    _ = try run(
        "/usr/bin/xcodebuild",
        [
            "-project", project.path, "-scheme", "RenewProfile", "-configuration", "Release",
            "-destination", "platform=iOS,id=" + device.udid, "-destination-timeout", "30", "-derivedDataPath",
            derived.path,
            "-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration", "-jobs", "1",
            "COMPILER_INDEX_STORE_ENABLE=NO",
            "CODE_SIGN_IDENTITY=Apple Development", "build",
        ], "Xcode 未完成签名，请检查 Apple 账号、网络、团队和设备连接。", timeout: 240)
    let app = derived.appendingPathComponent("Build/Products/Release-iphoneos/RenewProfile.app")
    let mobile = app.appendingPathComponent("embedded.mobileprovision")
    let meta = try profile(mobile)
    guard matches(meta, team: team, bundle: bundle, device: device), let expiry = meta["ExpirationDate"] as? Date,
        expiry > Date()
    else { throw Failure("描述文件与应用、设备或签名团队不符。") }
    if let after, expiry <= after { throw Failure("Apple 仍返回原有效期，未覆盖手机上的版本。稍后再试。") }
    let leaf = root.appendingPathComponent("identity")
    _ = try run("/usr/bin/codesign", ["-d", "--extract-certificates=" + leaf.path, app.path], "未读到开发证书。")
    let cert = try Data(contentsOf: root.appendingPathComponent("identity0"))
    guard (meta["DeveloperCertificates"] as? [Data])?.contains(cert) == true else {
        throw Failure("开发证书不在签名授权范围内。")
    }
    let fingerprint = Insecure.SHA1.hash(data: cert).map { String(format: "%02X", $0) }.joined()
    return (meta, mobile, fingerprint)
}

func entitlements(_ app: URL) throws -> JSON {
    var code: SecStaticCode?
    guard SecStaticCodeCreateWithPath(app as CFURL, SecCSFlags(), &code) == errSecSuccess, let code else {
        return [:]
    }
    var details: CFDictionary?
    let status = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &details)
    if status == errSecCSUnsigned { return [:] }
    guard status == errSecSuccess, let fields = details as? [String: Any] else { throw Failure("无法读取原始签名权限。") }
    return fields[kSecCodeInfoEntitlementsDict as String] as? JSON ?? [:]
}

func signingPlan(_ payload: Payload, team: String, retained: [String]?) throws -> ([URL], [String]) {
    let app = payload.app
    guard let walk = fm.enumerator(at: app, includingPropertiesForKeys: []) else { throw Failure("无法读取应用。") }
    var children = [URL]()
    while let url = autoreleasepool(invoking: { walk.nextObject() as? URL }) {
        if ["app", "appex", "framework", "dylib"].contains(url.pathExtension) { children.append(url) }
        if children.count > 1000 || megabytes() > 72 { throw Failure("此包超过签名资源上限。") }
    }
    let embedded = children.filter { ["appex", "app"].contains($0.pathExtension) }
    guard embedded.isEmpty else { throw Failure("此包包含扩展或 Watch 应用，需要单独的签名配置。已保留原包，请改用独立主应用构建。") }
    let original = try entitlements(app)
    let supported: Set<String> = [
        "application-identifier", "com.apple.developer.team-identifier", "get-task-allow",
        "keychain-access-groups", "com.apple.application-identifier",
    ]
    let unsupported = Set(original.keys).subtracting(supported)
    guard unsupported.isEmpty else {
        throw Failure("此包有个人团队无法直接重签的专用权限（\(unsupported.count) 项）。请使用对应团队在 Xcode 中签名。")
    }
    let oldGroups = original["keychain-access-groups"] as? [String] ?? []
    if let retained {
        guard retained == oldGroups, original["application-identifier"] as? String == team + "." + payload.bundle,
            original["com.apple.developer.team-identifier"] as? String == team
        else {
            throw Failure("原签名团队或权限有变化，已阻止覆盖。")
        }
    } else if !oldGroups.allSatisfy({ $0.hasSuffix("." + payload.bundle) }) {
        throw Failure("含共享钥匙串组，无法安全迁移。请保留原签名。")
    }
    return (children, oldGroups)
}

func sign(_ payload: Payload, record: Record, after: Date?) throws -> (Date, Date) {
    let app = payload.app
    let (children, oldGroups) = try signingPlan(payload, team: record.team, retained: record.retainedGroups)
    let (profileInfo, mobile, identity) = try requestProfile(
        bundle: record.bundle, team: record.team, device: record.device, after: after)
    guard let issued = profileInfo["CreationDate"] as? Date, let expires = profileInfo["ExpirationDate"] as? Date
    else { throw Failure("缺少签名日期。") }
    progress("正在签名并核对权限")
    let appID = record.team + "." + record.bundle
    var rights: JSON = [
        "application-identifier": appID, "get-task-allow": true,
        "com.apple.developer.team-identifier": record.team,
    ]
    if let retained = record.retainedGroups {
        let allowed = (profileInfo["Entitlements"] as? JSON)?["keychain-access-groups"] as? [String] ?? []
        guard payload.bundle == record.bundle,
            allowedExistingGroups(retained, team: record.team, bundle: record.bundle, authorized: allowed)
        else { throw Failure("新描述文件不允许沿用原钥匙串配置，未覆盖安装。") }
        if !retained.isEmpty { rights["keychain-access-groups"] = retained }
    } else if !oldGroups.isEmpty {
        rights["keychain-access-groups"] = [appID]
    }
    let file = scratch.appendingPathComponent("rights.plist")
    try PropertyListSerialization.data(fromPropertyList: rights, format: .xml, options: 0).write(
        to: file, options: .atomic)
    if record.bundle != payload.bundle {
        var meta = payload.plist
        meta["CFBundleIdentifier"] = record.bundle
        try PropertyListSerialization.data(fromPropertyList: meta, format: .binary, options: 0).write(
            to: app.appendingPathComponent("Info.plist"))
    }
    try Data(contentsOf: mobile).write(
        to: app.appendingPathComponent("embedded.mobileprovision"), options: .atomic)
    let base = ["--force", "--sign", identity, "--timestamp=none", "--generate-entitlement-der"]
    for url in children.filter({ ["framework", "dylib"].contains($0.pathExtension) }).sorted(by: {
        $0.path.count > $1.path.count
    }) {
        _ = try run("/usr/bin/codesign", base + [url.path], "内嵌框架签名失败。", timeout: 90)
    }
    _ = try run(
        "/usr/bin/codesign", base + ["--entitlements", file.path, app.path], "签名失败，请检查钥匙串和证书。", timeout: 150)
    _ = try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path], "签名完整性检查失败，未安装。", timeout: 120)
    let actual = try entitlements(app)
    guard
        (actual["keychain-access-groups"] as? [String] ?? [])
            == (rights["keychain-access-groups"] as? [String] ?? []),
        actual["application-identifier"] as? String == appID,
        actual["com.apple.developer.team-identifier"] as? String == record.team,
        try loadPlist(app.appendingPathComponent("Info.plist"))["CFBundleIdentifier"] as? String == record.bundle
    else { throw Failure("重签后的标识或权限不一致。") }
    return (issued, expires)
}
