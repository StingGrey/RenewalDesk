import Foundation
import NativeSupport

package typealias JSON = [String: Any]
package let fm = FileManager.default
package let folder = fm.homeDirectoryForCurrentUser.appendingPathComponent(
    "Library/Application Support/com.btorn.RenewalDesk", isDirectory: true)
package let dbURL = folder.appendingPathComponent("library.json")
package let jobURL = folder.appendingPathComponent("job.json")
package let tools = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers")

package func megabytes() -> Double { Double(physical_footprint()) / 1_048_576 }
package func limitMemory(_ mb: Int, onExcess: @escaping () -> Void) -> DispatchSourceTimer {
    let source = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    source.schedule(deadline: .now() + 3, repeating: 5, leeway: .seconds(1))
    source.setEventHandler { if megabytes() > Double(mb) { onExcess() } }
    source.resume()
    return source
}

package struct Failure: LocalizedError {
    package let text: String
    package init(_ text: String) { self.text = text }
    package var errorDescription: String? { text }
}

package struct Device: Codable, Identifiable, Equatable {
    package var id: String
    package var udid: String
    package var name: String
    package var os: String
    package init(id: String, udid: String, name: String, os: String) {
        self.id = id
        self.udid = udid
        self.name = name
        self.os = os
    }
}
package struct Record: Codable, Identifiable, Equatable {
    package var id: String = UUID().uuidString
    package var name: String
    package var bundle: String
    package var version: String
    package var build: String
    package var team: String
    package var device: Device
    package var issued: Date
    package var expiration: Date
    package var digest: String
    package var enabled = true
    package var retainedGroups: [String]?
    package var lastSuccess: Date?
    package var lastError: String?
    package var retry: Date?
    package var source: URL { folder.appendingPathComponent("Apps/\(id)/Original.ipa") }
    package var icon: URL { folder.appendingPathComponent("Apps/\(id)/icon.png") }
    package func due(days: Int) -> Date { expiration.addingTimeInterval(-Double(days) * 86400) }
    package func remaining(_ now: Date = Date()) -> String {
        let min = Int(ceil(expiration.timeIntervalSince(now) / 60))
        if min <= 0 { return "已过期" }
        if min < 60 { return "\(min) 分钟" }
        let hours = min / 60
        return hours >= 24 ? "\(hours/24) 天 \(hours%24) 小时" : "\(hours) 小时 \(min%60) 分"
    }
    package func shouldRenew(at now: Date, days: Int) -> Bool {
        enabled && due(days: days) <= now && (retry ?? .distantPast) <= now
    }
    package init(
        name: String, bundle: String, version: String, build: String, team: String, device: Device, issued: Date,
        expiration: Date, digest: String
    ) {
        self.name = name
        self.bundle = bundle
        self.version = version
        self.build = build
        self.team = team
        self.device = device
        self.issued = issued
        self.expiration = expiration
        self.digest = digest
    }
}

package struct Event: Codable, Identifiable, Equatable {
    package var id = UUID()
    package var date = Date()
    package var message: String
    package var level: Int
    package init(_ message: String, _ level: Int = 0) {
        self.message = message
        self.level = level
    }
}
package struct Library: Codable, Equatable {
    package var records: [Record] = []
    package var auto = true
    package var days = 3
    package var hours = 6
    package var next = Date.distantPast
    package var checked: Date?
    package var live: [String: Date] = [:]
    package var events: [Event] = []
    package var devices: [Device] = []
    package var teams: [String] = []
    package var launchStatus = ""
    // Optional keys keep existing 1.0 libraries decodable.
    package var discovered: [DeviceApp]?
    // Keyed by the physical device, independent of CoreDevice pairing IDs and managed records.
    package var slotScans: [String: SlotSnapshot]?
    // Per-device 3 App Bypass compatibility state (e.g. lara-f2), keyed by physical device UDID.
    package var bypasses: [String: BypassState]?
    package var trustedFolders: [String]?
    package var excluded: Set<String>?
    package var availableCount: Int {
        (discovered ?? []).filter { !isManaged($0) && $0.profileID != nil }.count
    }
    package func isManaged(_ app: DeviceApp) -> Bool {
        records.contains { $0.device.udid == app.device.udid && $0.bundle == app.bundle }
    }
    package var lastNotice: Date?
    package init() {}
    package static func read() throws -> Library {
        guard fm.fileExists(atPath: dbURL.path) else { return Library() }
        return try JSONDecoder().decode(Library.self, from: Data(contentsOf: dbURL))
    }
    package mutating func log(_ text: String, _ level: Int = 0) {
        events.insert(Event(text, level), at: 0)
        events = Array(events.prefix(120))
    }
    package mutating func save() throws {
        try write(self, to: dbURL)
    }
    package func needsCheck(_ date: Date) -> Bool {
        guard auto && records.contains(where: \.enabled) else { return false }
        return next <= date || records.contains { $0.enabled && ($0.retry ?? .distantFuture) <= date }
    }
    package func isLive(_ device: Device) -> Bool {
        guard let date = live[device.id] else { return false }
        return Date().timeIntervalSince(date) < 600
    }
    package func nextTime() -> Date { records.filter(\.enabled).compactMap(\.retry).reduce(next, min) }
}
package struct Job: Codable, Equatable {
    package var label: String
    package var busy: Bool
    package var pid: Int32
    package var failure: Bool
    package var when = Date()
    package init(_ label: String, busy: Bool = true, failure: Bool = false) {
        self.label = label
        self.busy = busy
        self.failure = failure
        self.pid = getpid()
    }
    package static func current() -> Job? {
        guard let data = try? Data(contentsOf: jobURL), var item = try? JSONDecoder().decode(Job.self, from: data)
        else { return nil }
        if item.busy && (kill(item.pid, 0) != 0 || item.when.timeIntervalSinceNow < -1800) {
            item.label = "上次任务中断，请重试"
            item.busy = false
            item.failure = true
        }
        return item
    }
}
package func makeDir(_ url: URL) throws {
    try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
}
package func write<T: Encodable>(_ item: T, to url: URL) throws {
    try makeDir(url.deletingLastPathComponent())
    try JSONEncoder().encode(item).write(to: url, options: .atomic)
}
package func formatted(_ date: Date, year: Bool = false) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.dateFormat = year ? "yyyy 年 M 月 d 日 HH:mm" : "M 月 d 日 HH:mm"
    return f.string(from: date)
}
package func legalBundle(_ text: String) -> Bool {
    text.count < 190
        && text.range(of: #"^[A-Za-z0-9][A-Za-z0-9-]*(\.[A-Za-z0-9][A-Za-z0-9-]*)+$"#, options: .regularExpression)
            != nil
}
package func loadPlist(_ url: URL) throws -> JSON {
    guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) < 4_000_000,
        let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? JSON
    else { throw Failure("无法读取应用信息。") }
    return info
}
package func startWorker(_ url: URL, _ args: [String]) throws -> Process {
    let p = Process()
    p.executableURL = url
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
    return p
}
