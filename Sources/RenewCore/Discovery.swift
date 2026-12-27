import Foundation

package func normalizeBundlePath(_ raw: String) -> String {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.hasPrefix("file://"), let url = URL(string: text) {
        text = url.path
    }
    while text.count > 1 && text.hasSuffix("/") {
        text.removeLast()
    }
    if text.hasPrefix("/private/") {
        text.removeFirst("/private".count)
    }
    return text.precomposedStringWithCanonicalMapping
}

package struct DeviceApp: Codable, Equatable, Identifiable {
    package let device: Device
    package let bundle: String
    package let name: String
    package let version: String
    package let build: String
    package var team: String?
    package var profileID: String?
    package var personalProfile: Bool?
    package var bundlePath: String?
    package var containerAccessible: Bool?
    package var note: String?
    package var seen: Date
    package var id: String { device.udid + "|" + bundle }
    package init?(device: Device, app: JSON) {
        guard app["builtByDeveloper"] as? Bool == true,
            app["defaultApp"] as? Bool != true, app["appClip"] as? Bool != true,
            let identifier = app["bundleIdentifier"] as? String, legalBundle(identifier),
            let version = app["version"] as? String, !version.isEmpty,
            let build = app["bundleVersion"] as? String, !build.isEmpty
        else { return nil }
        self.device = device
        self.name = String((app["name"] as? String ?? identifier).prefix(70))
        self.bundle = identifier
        self.build = build
        self.version = version
        if let rawURL = app["url"] as? String {
            let normalized = normalizeBundlePath(rawURL)
            self.bundlePath = normalized.isEmpty ? nil : normalized
        }
        self.containerAccessible = app["containerAccessible"] as? Bool
        self.seen = Date()
    }
    package func matchesInfo(_ dict: JSON) -> Bool {
        dict["CFBundleIdentifier"] as? String == bundle && dict["CFBundleShortVersionString"] as? String == version
            && dict["CFBundleVersion"] as? String == build
    }
    package func canAutoAdd(to db: Library) -> Bool {
        team != nil && profileID != nil && !db.isManaged(self) && db.excluded?.contains(id) != true
    }
}

package func allowedExistingGroups(_ groups: [String], team: String, bundle: String, authorized: [String]) -> Bool
{
    // Only compare existing grants. New imports never acquire the legacy wildcard.
    groups.allSatisfy { group in
        if group == team + "." + bundle { return authorized.contains(group) || authorized.contains(team + ".*") }
        return group == team + ".*" && authorized.contains(group)
    }
}
