import Foundation

/// Per-device compatibility state for 3 App Bypass tools (such as lara-f2).
/// iOS installd re-adds the free-profile xattr on each install/renewal, so the user
/// must re-run bypass on device after every 3 distinct newly installed/renewed apps,
/// while Apple's server-side free account cap remains 10 App IDs per 7 days.
package struct BypassState: Codable, Equatable {
    package static let batchLimit = 3
    package static let appIDLimit = 10
    package var enabled: Bool
    package var pending: Set<String> = []
    package var awaitingBypass: Bool = false
    package var lastConfirmed: Date?

    package init(
        enabled: Bool = true, pending: Set<String> = [], awaitingBypass: Bool = false, lastConfirmed: Date? = nil
    ) {
        self.enabled = enabled
        self.pending = pending
        self.awaitingBypass = awaitingBypass
        self.lastConfirmed = lastConfirmed
    }

    package var batchUsed: Int { awaitingBypass ? Self.batchLimit : min(Self.batchLimit, pending.count) }
    package var batchRemaining: Int { max(0, Self.batchLimit - batchUsed) }
    package var needsBypass: Bool { enabled && (awaitingBypass || pending.count >= Self.batchLimit) }

    package func wouldExceedBatch(installing bundle: String) -> Bool {
        guard enabled else { return false }
        if awaitingBypass { return true }
        return !pending.contains(bundle) && pending.count >= Self.batchLimit
    }

    package static func isBypassTool(bundle: String, name: String) -> Bool {
        let b = bundle.lowercased()
        let n = name.lowercased()
        return b.contains("lara") || n.contains("lara") || b.contains("sparsebox") || n.contains("sparsebox")
    }
}

/// Personal Team installations are limited per physical device. Keep only the display
/// information, never the profile list, entitlements or certificate data.
package struct SlotSnapshot: Codable, Equatable {
    package static let capacity = 3
    package let scanned: Date
    package private(set) var occupants: [String: String] = [:]
    package private(set) var partial = false
    package var outdated = false
    package var available: Int { max(0, Self.capacity - occupants.count) }

    package static func sevenDays(from issued: Date, to expiry: Date) -> Bool {
        abs(expiry.timeIntervalSince(issued) - 7 * 86400) < 60
    }

    package init(
        device: Device, apps: [DeviceApp], profiles: JSON?, records: [Record], now: Date,
        incompleteInventory: Bool = false
    ) {
        scanned = now
        partial = incompleteInventory
        let installed = apps.filter { $0.device.udid == device.udid }
        guard !installed.isEmpty else { return }
        let list = profiles?["provisioningProfiles"] as? [JSON]
        partial =
            partial || list?.isEmpty != false
            || (profiles?["partialProvisioningProfiles"] as? [JSON])?.isEmpty == false
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let standard = ISO8601DateFormatter()
        func date(_ value: Any?) -> Date? {
            guard let text = value as? String else { return nil }
            return precise.date(from: text) ?? standard.date(from: text)
        }

        // The device can retain several profiles after a renewal. Match the installed
        // main bundle before counting, even when no archive is managed on this Mac.
        var other = Set<String>()
        var expired = Set<String>()
        for profile in list ?? [] {
            guard let issued = date(profile["creationDate"]), let expiry = date(profile["expirationDate"]),
                expiry > issued, issued <= now
            else {
                partial = true
                continue
            }
            let short = Self.sevenDays(from: issued, to: expiry)
            let uuid = (profile["uuid"] as? String)?.uppercased()
            let local = installed.first { uuid != nil && $0.profileID?.uppercased() == uuid }
            let personal = local?.personalProfile ?? short
            if profile["hasExpired"] as? Bool == true || expiry <= now {
                if personal, let app = local ?? Self.match(profile, in: installed) { expired.insert(app.bundle) }
                continue
            }
            guard let app = local ?? Self.match(profile, in: installed) else {
                // A custom profile label can hide the bundle ID. Don't invent a match.
                if personal && !Self.hasExplicitBundle(profile) { partial = true }
                continue
            }
            if personal {
                occupants[app.bundle] = app.name
            } else {
                other.insert(app.bundle)
            }
        }
        if !other.isDisjoint(with: occupants.keys) { partial = true }
        // Older Xcode versions may not support profile listing. A local record alone
        // is never evidence of an installation. Require a current device listing too.
        for app in installed where occupants[app.bundle] == nil && !other.contains(app.bundle) {
            let managed = records.contains {
                $0.device.udid == device.udid && $0.bundle == app.bundle
                    && $0.version == app.version && $0.build == app.build
                    && (app.team == nil || app.team == $0.team)
                    && $0.issued <= now && $0.expiration > now && Self.sevenDays(from: $0.issued, to: $0.expiration)
            }
            if app.personalProfile ?? managed {
                occupants[app.bundle] = app.name
                partial = true
            }
        }
        if !expired.subtracting(other).isSubset(of: occupants.keys) {
            partial = true
        }
    }

    private static func hasExplicitBundle(_ profile: JSON) -> Bool {
        guard let name = profile["name"] as? String, name.hasPrefix("iOS Team Provisioning Profile: ") else {
            return false
        }
        return legalBundle(String(name.dropFirst("iOS Team Provisioning Profile: ".count)))
    }

    private static func match(_ profile: JSON, in apps: [DeviceApp]) -> DeviceApp? {
        let name = profile["name"] as? String ?? ""
        let label = profile["appIdentifier"] as? String ?? ""
        let team = profile["teamIdentifier"] as? String ?? ""
        // Xcode can return a human-readable App ID name ("XC com example app").
        // Prefer a full bundle match. Never match a parent against an extension.
        if hasExplicitBundle(profile) {
            return apps.first { name == "iOS Team Provisioning Profile: " + $0.bundle }
        }
        if let exact = apps.first(where: {
            label == $0.bundle || label == team + "." + $0.bundle || name == $0.bundle
        }) {
            return exact
        }
        let matches = apps.filter { label == "XC " + $0.bundle.replacingOccurrences(of: ".", with: " ") }
        return matches.count == 1 ? matches[0] : nil
    }

    package func isCurrent(at now: Date) -> Bool {
        !outdated && now.timeIntervalSince(scanned) < 600
    }

    package func isPartial(bypass: BypassState? = nil) -> Bool {
        if let bypass, bypass.enabled {
            return partial || occupants.count > BypassState.appIDLimit
        }
        return partial || occupants.count > Self.capacity
    }

    package enum Level { case full, lastSlot, available, unknown }

    package func level(at now: Date, bypass: BypassState? = nil) -> Level {
        if let bypass, bypass.enabled {
            if bypass.needsBypass { return .full }
            guard isCurrent(at: now), !isPartial(bypass: bypass) else { return .unknown }
            if occupants.count >= BypassState.appIDLimit { return .full }
            if occupants.count >= BypassState.appIDLimit - 1 || bypass.batchRemaining == 1 { return .lastSlot }
            return .available
        }
        guard isCurrent(at: now), !isPartial(bypass: nil) else { return .unknown }
        switch available {
        case 0: return .full
        case 1: return .lastSlot
        default: return .available
        }
    }

    package func summary(at now: Date, bypass: BypassState? = nil) -> String {
        if let bypass, bypass.enabled {
            if bypass.needsBypass {
                return "需先绕过 · 已装 \(occupants.count)/\(BypassState.appIDLimit)"
            }
            let prefix = isCurrent(at: now) ? "" : "上次"
            if isPartial(bypass: bypass) && occupants.isEmpty { return prefix + "未能确认" }
            return "\(prefix)绕过模式 · 已装 \(occupants.count)/\(BypassState.appIDLimit)"
        }
        let uncertain = isPartial(bypass: nil)
        let prefix = isCurrent(at: now) ? "" : "上次"
        if uncertain && occupants.isEmpty { return prefix + "未能确认" }
        let label = uncertain && available > 0 ? "最多剩余" : "预计剩余"
        return "\(prefix)\(label) \(available) / \(Self.capacity)"
    }

    package func sidebarTitle(at now: Date, bypass: BypassState? = nil) -> String {
        if let bypass, bypass.enabled {
            if bypass.needsBypass {
                return "待绕过 \(occupants.count)/\(BypassState.appIDLimit)"
            }
            if isPartial(bypass: bypass) && occupants.isEmpty { return "绕过待确认" }
            let prefix = isCurrent(at: now) ? "绕过" : "上次"
            return "\(prefix) \(occupants.count)/\(BypassState.appIDLimit)"
        }
        let uncertain = isPartial(bypass: nil)
        if uncertain && occupants.isEmpty { return "槽位待确认" }
        let title = isCurrent(at: now) ? (uncertain ? "最多剩余" : "剩余槽位") : (uncertain ? "上次上限" : "上次剩余")
        return "\(title) \(available)/\(Self.capacity)"
    }
}

extension Library {
    package mutating func disconnected(_ device: Device) {
        live[device.id] = nil
        slotScans?[device.udid]?.outdated = true
    }

    package mutating func storeSlots(_ scan: SlotSnapshot, for device: Device) {
        if slotScans == nil { slotScans = [:] }
        slotScans?[device.udid] = scan
    }

    package func bypass(for device: Device) -> BypassState? {
        bypass(udid: device.udid)
    }

    package func bypass(udid: String) -> BypassState? {
        guard let state = bypasses?[udid], state.enabled else { return nil }
        return state
    }

    package mutating func setBypass(_ enabled: Bool, for udid: String) {
        if enabled {
            if bypasses == nil { bypasses = [:] }
            var current = bypasses?[udid] ?? BypassState(enabled: true)
            current.enabled = true
            bypasses?[udid] = current
        } else {
            bypasses?[udid] = nil
            if bypasses?.isEmpty == true { bypasses = nil }
        }
    }

    package mutating func noteBypassInstall(bundle: String, for device: Device, at now: Date = Date()) {
        guard var state = bypasses?[device.udid], state.enabled else { return }
        if state.awaitingBypass || (!state.pending.contains(bundle) && state.pending.count >= BypassState.batchLimit) {
            // An install succeeding past a full batch proves the user already ran bypass on device.
            state.pending = [bundle]
            state.awaitingBypass = false
            state.lastConfirmed = now
        } else {
            state.pending.insert(bundle)
        }
        bypasses?[device.udid] = state
    }

    package mutating func markBypassFull(for device: Device) {
        guard var state = bypasses?[device.udid], state.enabled else { return }
        state.awaitingBypass = true
        bypasses?[device.udid] = state
    }

    package mutating func confirmBypass(for udid: String, at now: Date = Date()) {
        guard var state = bypasses?[udid], state.enabled else { return }
        state.pending = []
        state.awaitingBypass = false
        state.lastConfirmed = now
        bypasses?[udid] = state
        for i in records.indices where records[i].device.udid == udid {
            if records[i].lastError?.contains("3 App Bypass") == true
                || records[i].lastError?.contains("绕过") == true
            {
                records[i].lastError = nil
                records[i].retry = nil
            }
        }
        next = min(next, now)
    }
}
