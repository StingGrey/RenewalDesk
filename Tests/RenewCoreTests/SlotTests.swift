import XCTest

@testable import RenewCore

final class SlotTests: XCTestCase {
    let phone = Device(id: "phone", udid: "one", name: "iPhone", os: "27")
    let pad = Device(id: "pad", udid: "two", name: "iPad", os: "27")
    let now = Date(timeIntervalSince1970: 1_704_240_000)  // 2024-01-03 UTC

    private func app(_ name: String, on device: Device? = nil) -> DeviceApp {
        DeviceApp(
            device: device ?? phone,
            app: [
                "builtByDeveloper": true, "bundleIdentifier": "com.demo." + name,
                "name": name, "version": "1.0", "bundleVersion": "42",
            ])!
    }
    private func profile(_ name: String, team: String = "A123456789") -> JSON {
        [
            "uuid": UUID().uuidString, "teamIdentifier": team, "appIdentifier": "XC com demo " + name,
            "name": "iOS Team Provisioning Profile: com.demo." + name,
            "creationDate": "2024-01-01T00:00:00.000Z", "expirationDate": "2024-01-08T00:00:00Z",
            "hasExpired": false,
        ]
    }
    private func scan(_ apps: [DeviceApp], profiles: [JSON]? = nil, records: [Record] = []) -> SlotSnapshot {
        let result: JSON? = profiles.map { ["provisioningProfiles": $0, "partialProvisioningProfiles": [JSON]()] }
        return SlotSnapshot(device: phone, apps: apps, profiles: result, records: records, now: now)
    }
    func testCountsInstalledBundlesOnceAcrossTeamsAndIgnoresOtherDevices() {
        let a = app("a")
        let b = app("b")
        let snapshot = scan(
            [a, a, b, app("c", on: pad), app("unknown")],
            profiles: [profile("a"), profile("a"), profile("b", team: "B123456789"), profile("c"), profile("gone")])
        XCTAssertEqual(snapshot.occupants, [a.bundle: a.name, b.bundle: b.name])
        XCTAssertEqual(snapshot.available, 1)
        XCTAssertFalse(snapshot.partial)
        XCTAssertEqual(snapshot.scanned, now)
    }
    func testOnlyActiveShortProfilesCountEvenWhenLongProfileExpiresSoon() {
        var long = profile("long")
        var expired = profile("expired")
        var flagged = profile("flagged")
        long["creationDate"] = "2023-01-08T00:00:00Z"
        expired["creationDate"] = "2023-12-26T00:00:00Z"
        expired["expirationDate"] = "2024-01-02T00:00:00Z"
        flagged["hasExpired"] = true
        let snapshot = scan([app("long"), app("expired"), app("flagged")], profiles: [long, expired, flagged])
        XCTAssertTrue(snapshot.occupants.isEmpty)
        XCTAssertEqual(snapshot.available, 3)
    }
    func testFallbackRequiresMatchingDeviceVersionBuildAndOriginalDuration() {
        let a = app("a")
        var record = Record(
            name: a.name, bundle: a.bundle, version: a.version, build: a.build, team: "A123456789",
            device: phone, issued: now, expiration: now.addingTimeInterval(7 * 86400), digest: "test")
        record.enabled = false
        let snapshot = scan([a], records: [record])
        XCTAssertTrue(snapshot.partial)
        XCTAssertEqual(snapshot.available, 2)
        var other = record
        var upgraded = record
        var rebuilt = record
        var long = record
        other.device = pad
        upgraded.version = "2.0"
        rebuilt.build = "43"
        long.issued = now.addingTimeInterval(-358 * 86400)
        for mismatch in [other, upgraded, rebuilt, long] {
            XCTAssertEqual(scan([a], records: [mismatch]).available, 3)
        }
        XCTAssertEqual(scan([], profiles: [], records: [record]).available, 3)
    }
    func testUnmanagedPersonalAppStillCountsWhenDeviceProfilesAreIncomplete() {
        var a = app("a")
        a.personalProfile = true
        let result: JSON = ["provisioningProfiles": [JSON](), "partialProvisioningProfiles": [profile("b")]]
        let snapshot = SlotSnapshot(
            device: phone, apps: [a, app("unknown")], profiles: result, records: [], now: now)
        XCTAssertTrue(snapshot.partial)
        XCTAssertEqual(snapshot.occupants, [a.bundle: a.name])
        XCTAssertEqual(snapshot.available, 2)
    }
    func testAvailableNeverGoesNegative() {
        let names = ["a", "b", "c", "d"]
        XCTAssertEqual(scan(names.map { app($0) }, profiles: names.map { profile($0) }).available, 0)
    }
    func testSlotLevelThresholdsAndUnknownResults() {
        let expected: [SlotSnapshot.Level] = [.available, .available, .lastSlot, .full]
        for count in 0...3 {
            let names = ["a", "b", "c"].prefix(count)
            let snapshot = scan(names.map { app($0) }, profiles: names.map { profile($0) })
            XCTAssertEqual(snapshot.level(at: now), expected[count])
            XCTAssertEqual(snapshot.level(at: now.addingTimeInterval(600)), .unknown)
        }
        XCTAssertEqual(scan([app("a")]).level(at: now), .unknown)
    }

    func testSidebarDistinguishesFreshStaleAndIncompleteScans() {
        let snapshot = scan([app("a"), app("b")], profiles: [profile("a"), profile("b")])
        XCTAssertEqual(snapshot.sidebarTitle(at: now), "剩余槽位 1/3")
        XCTAssertEqual(snapshot.sidebarTitle(at: now.addingTimeInterval(600)), "上次剩余 1/3")
        var db = Library()
        db.storeSlots(snapshot, for: phone)
        db.live[phone.id] = now
        db.disconnected(phone)
        XCTAssertNil(db.live[phone.id])
        XCTAssertEqual(db.slotScans?[phone.udid]?.sidebarTitle(at: now), "上次剩余 1/3")
        let missing = SlotSnapshot(
            device: phone, apps: [], profiles: nil, records: [], now: now, incompleteInventory: true)
        XCTAssertEqual(missing.sidebarTitle(at: now), "槽位待确认")
        XCTAssertEqual(scan([], profiles: []).sidebarTitle(at: now), "剩余槽位 3/3")
        let all = ["a", "b", "c"]
        XCTAssertEqual(
            scan(all.map { app($0) }, profiles: all.map { profile($0) }).sidebarTitle(at: now), "剩余槽位 0/3")
    }

    func testLocalUUIDAndRemoteLabelWithoutProfileName() {
        var a = app("a")
        var local = profile("a")
        var remote = profile("b")
        a.profileID = local["uuid"] as? String
        a.personalProfile = true
        local["name"] = "Custom"
        local["appIdentifier"] = "Private"
        remote["name"] = "Custom"
        let snapshot = scan([a, app("b")], profiles: [local, remote, profile("a.extension")])
        XCTAssertEqual(snapshot.occupants.count, 2)
        XCTAssertFalse(snapshot.partial)
        a.personalProfile = false
        XCTAssertEqual(scan([a], profiles: [local]).available, 3)
        XCTAssertEqual(scan([app("b")], profiles: [local]).sidebarTitle(at: now), "槽位待确认")
    }
    func testOriginalLibraryAndSuccessfulEmptyScanRemainDistinct() throws {
        var original = Library()
        original.discovered = [app("a")]
        var db = try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(original))
        XCTAssertNil(db.slotScans)
        XCTAssertNil(db.discovered?.first?.personalProfile)
        db.slotScans = [phone.udid: scan([], profiles: [])]
        let saved = try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(db))
        XCTAssertEqual(saved, db)
        XCTAssertEqual(saved.slotScans?[phone.udid]?.available, 3)
        XCTAssertEqual(saved.slotScans?[phone.udid]?.partial, false)
        XCTAssertNil(saved.slotScans?[pad.udid])
    }

    func testBypassModeAllowsUpToTenAppsAndTracksBatchOfThree() throws {
        let names = ["a", "b", "c", "d", "e"]
        let snapshot = scan(names.map { app($0) }, profiles: names.map { profile($0) })
        // Standard mode treats >3 as uncertain; bypass mode accepts 5/10 cleanly.
        XCTAssertTrue(snapshot.isPartial(bypass: nil))
        XCTAssertEqual(snapshot.level(at: now, bypass: nil), .unknown)

        var db = Library()
        db.setBypass(true, for: phone.udid)
        let active = try XCTUnwrap(db.bypass(for: phone))
        XCTAssertFalse(snapshot.isPartial(bypass: active))
        XCTAssertEqual(snapshot.level(at: now, bypass: active), .available)
        XCTAssertEqual(snapshot.sidebarTitle(at: now, bypass: active), "绕过 5/10")
        XCTAssertEqual(snapshot.summary(at: now, bypass: active), "绕过模式 · 已装 5/10")

        // Installing 3 distinct apps fills the batch; re-installing an already pending bundle does not.
        db.noteBypassInstall(bundle: "com.demo.a", for: phone, at: now)
        db.noteBypassInstall(bundle: "com.demo.a", for: phone, at: now)
        db.noteBypassInstall(bundle: "com.demo.b", for: phone, at: now)
        XCTAssertEqual(db.bypass(for: phone)?.batchRemaining, 1)
        XCTAssertEqual(snapshot.level(at: now, bypass: db.bypass(for: phone)), .lastSlot)

        db.noteBypassInstall(bundle: "com.demo.c", for: phone, at: now)
        let full = try XCTUnwrap(db.bypass(for: phone))
        XCTAssertTrue(full.needsBypass)
        XCTAssertTrue(full.wouldExceedBatch(installing: "com.demo.d"))
        XCTAssertFalse(full.wouldExceedBatch(installing: "com.demo.a"))
        XCTAssertEqual(snapshot.level(at: now, bypass: full), .full)
        XCTAssertEqual(snapshot.sidebarTitle(at: now, bypass: full), "待绕过 5/10")

        // A 4th install succeeding proves the user already bypassed on device and auto-resets batch to 1.
        db.noteBypassInstall(bundle: "com.demo.d", for: phone, at: now.addingTimeInterval(60))
        let reset = try XCTUnwrap(db.bypass(for: phone))
        XCTAssertFalse(reset.needsBypass)
        XCTAssertEqual(reset.pending, ["com.demo.d"])
        XCTAssertEqual(reset.lastConfirmed, now.addingTimeInterval(60))
    }

    func testBypassConfirmClearsAwaitingStateAndRetryErrors() throws {
        var db = Library()
        db.setBypass(true, for: phone.udid)
        var rec = Record(
            name: "Demo", bundle: "com.demo.d", version: "1.0", build: "1", team: "A123456789",
            device: phone, issued: now, expiration: now.addingTimeInterval(7 * 86400), digest: "x")
        rec.lastError = "等待在手机执行 3 App Bypass 后继续续签。"
        rec.retry = now.addingTimeInterval(3600)
        db.records = [rec]
        db.markBypassFull(for: phone)
        XCTAssertTrue(try XCTUnwrap(db.bypass(for: phone)).needsBypass)

        db.confirmBypass(for: phone.udid, at: now.addingTimeInterval(120))
        let state = try XCTUnwrap(db.bypass(for: phone))
        XCTAssertFalse(state.needsBypass)
        XCTAssertTrue(state.pending.isEmpty)
        XCTAssertNil(db.records[0].lastError)
        XCTAssertNil(db.records[0].retry)

        XCTAssertTrue(BypassState.isBypassTool(bundle: "com.bluerain.laraf2", name: "lara-f2"))
        XCTAssertTrue(BypassState.isBypassTool(bundle: "com.demo.tool", name: "SparseBox"))
        XCTAssertFalse(BypassState.isBypassTool(bundle: "com.btorn.mashangqu", name: "码上取"))

        // Existing libraries without bypasses key remain decodable.
        let data = try JSONEncoder().encode(Library())
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? JSON)
        json.removeValue(forKey: "bypasses")
        let decoded = try JSONDecoder().decode(Library.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(decoded.bypasses)
    }
}
