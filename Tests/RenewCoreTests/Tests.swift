import NativeSupport
import XCTest

@testable import RenewCore

final class Tests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    func sample() -> Record {
        Record(
            name: "Example", bundle: "test.example", version: "1.0", build: "1", team: "A123456789",
            device: Device(id: "demo", udid: "sample", name: "iPhone", os: "27"),
            issued: now, expiration: now.addingTimeInterval(7 * 86400), digest: "fixture")
    }
    func testThreshold() {
        var r = sample()
        XCTAssertFalse(r.shouldRenew(at: now.addingTimeInterval(4 * 86400 - 1), days: 3))
        XCTAssertTrue(r.shouldRenew(at: now.addingTimeInterval(4 * 86400), days: 3))
        XCTAssertTrue(r.shouldRenew(at: now.addingTimeInterval(8 * 86400), days: 3))
        r.enabled = false
        XCTAssertFalse(r.shouldRenew(at: now.addingTimeInterval(8 * 86400), days: 3))
    }
    func testRetryOverridesSixHourCheck() {
        var db = Library()
        var r = sample()
        db.next = now.addingTimeInterval(6 * 3600)
        r.retry = now.addingTimeInterval(3600)
        db.records = [r]
        XCTAssertFalse(db.needsCheck(now))
        XCTAssertTrue(db.needsCheck(now.addingTimeInterval(3600)))
        db.auto = false
        XCTAssertFalse(db.needsCheck(now.addingTimeInterval(7200)))
    }
    func testOfflineDoesNotSignEarly() {
        var r = sample()
        r.retry = now.addingTimeInterval(5 * 86400)
        XCTAssertFalse(r.shouldRenew(at: now.addingTimeInterval(4 * 86400), days: 3))
        XCTAssertTrue(r.shouldRenew(at: now.addingTimeInterval(5 * 86400), days: 3))
    }
    func testNameAndBundle() {
        XCTAssertTrue(legalBundle("com.example.notebook"))
        for name in ["a..a", "../../abc", "bad*", "com.apple.\"123", "example;", "t.foo/../"] {
            XCTAssertFalse(legalBundle(name))
        }
    }
    func testLogIsBounded() {
        var state = Library()
        for i in 0..<140 { state.log(String(i)) }
        XCTAssertEqual(state.events.count, 120)
        XCTAssertEqual(state.events.first?.message, "139")
    }
    func testRoundTripAndExpiry() throws {
        var db = Library()
        db.records = [sample()]
        let data = try JSONEncoder().encode(db)
        let output = try JSONDecoder().decode(Library.self, from: data)
        XCTAssertEqual(output, db)
        XCTAssertEqual(output.records[0].remaining(now.addingTimeInterval(7 * 86400)), "已过期")
        XCTAssertEqual(output.records[0].remaining(now), "7 天 0 小时")
    }
    func testRefuseInvalidArchive() throws {
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try makeDir(dir)
        defer { try? fm.removeItem(at: dir) }
        let input = dir.appendingPathComponent("bad.ipa")
        try Data("Not a ZIP".utf8).write(to: input)
        XCTAssertNotEqual(unpack_ipa(input.path, dir.path), 0)
    }
    func testNoConfiguredApplications() {
        XCTAssertFalse(Library().needsCheck(now))
    }
}
