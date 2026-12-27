import XCTest

@testable import RenewCore

final class DiscoveryTests: XCTestCase {
    let device = Device(id: "phone", udid: "local", name: "iPhone", os: "27.0")
    let app: JSON = [
        "builtByDeveloper": true, "defaultApp": false, "appClip": false, "bundleIdentifier": "com.demo.client",
        "version": "1.2", "bundleVersion": "42", "name": "Fixture",
    ]
    func testRejectStoreApplicationsAndClips() {
        for (key, value) in [("builtByDeveloper", false), ("defaultApp", true), ("appClip", true)] {
            var item = app
            item[key] = value
            XCTAssertNil(DeviceApp(device: device, app: item))
        }
    }
    func testIdentityAndBothVersionsRequired() throws {
        let candidate = try XCTUnwrap(DeviceApp(device: device, app: app))
        let metadata: JSON = [
            "CFBundleIdentifier": "com.demo.client", "CFBundleShortVersionString": "1.2", "CFBundleVersion": "42",
        ]
        XCTAssertTrue(candidate.matchesInfo(metadata))
        for key in metadata.keys {
            var other = metadata
            other[key] = "changed"
            XCTAssertFalse(candidate.matchesInfo(other))
        }
    }
    func testOnlyMatchedUnmanagedNonRemovedApplicationsCanAutoAdd() throws {
        var candidate = try XCTUnwrap(DeviceApp(device: device, app: app))
        var db = Library()
        XCTAssertFalse(candidate.canAutoAdd(to: db))
        candidate.team = "team"
        candidate.profileID = "profile"
        XCTAssertTrue(candidate.canAutoAdd(to: db))
        db.excluded = [candidate.id]
        XCTAssertFalse(candidate.canAutoAdd(to: db))
        db.excluded = nil
        db.records = [
            Record(
                name: "Fixture", bundle: candidate.bundle, version: "1.2", build: "42", team: "team",
                device: device, issued: Date(), expiration: .distantFuture, digest: "test")
        ]
        XCTAssertFalse(candidate.canAutoAdd(to: db))
        db.records[0].device.udid = "another"
        XCTAssertTrue(candidate.canAutoAdd(to: db))
    }
    func testLegacyGroupMustBeExplicitlyAllowedForSameTeam() {
        let team = "TEAM1"
        let bundle = "com.demo.client"
        XCTAssertTrue(allowedExistingGroups(["TEAM1.*"], team: team, bundle: bundle, authorized: ["TEAM1.*"]))
        XCTAssertFalse(
            allowedExistingGroups(["TEAM1.*"], team: team, bundle: bundle, authorized: ["TEAM1.com.demo.client"]))
        XCTAssertFalse(allowedExistingGroups(["OTHER.*"], team: team, bundle: bundle, authorized: ["TEAM1.*"]))
        XCTAssertFalse(
            allowedExistingGroups(["TEAM1.shared"], team: team, bundle: bundle, authorized: ["TEAM1.*"]))
    }
    func testReadsOriginalDatabase() throws {
        let data = try JSONEncoder().encode(Library())
        var keys = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? JSON)
        for key in ["discovered", "excluded", "trustedFolders"] { keys.removeValue(forKey: key) }
        let db = try JSONDecoder().decode(Library.self, from: JSONSerialization.data(withJSONObject: keys))
        XCTAssertNil(db.discovered)
        XCTAssertEqual(db.availableCount, 0)
    }
}
