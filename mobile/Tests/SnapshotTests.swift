import XCTest
@testable import UsageBarMobile

final class SnapshotTests: XCTestCase {
    private func payload(_ percent: String = "52", schema: Int = 1) -> Data {
        Data("""
        {"schemaVersion":\(schema),"generatedAt":"2026-12-13T12:00:00.001Z","providers":[{"id":"claude","name":"Claude","status":"ok","updatedAt":"2026-12-13T12:00:00Z","windows":[{"id":"weekly","label":"Week","usedPercent":\(percent),"resetsAt":"2026-12-18T12:00:00.000Z","durationSeconds":604800}]}]}
        """.utf8)
    }
    func testAcceptsBothTimestampFormatsAndPreservesUsage() throws {
        let snapshot = try UsageSnapshot.decode(payload())
        XCTAssertEqual(snapshot.providers.first?.windows.first?.remainingPercent, 48)
        XCTAssertTrue(snapshot.providers[0].isFresh(at: snapshot.generatedAt))
        XCTAssertFalse(snapshot.providers[0].isFresh(at: snapshot.generatedAt.addingTimeInterval(301)))
    }
    func testRejectsInvalidPercentAndUnknownSchema() {
        XCTAssertThrowsError(try UsageSnapshot.decode(payload("-1")))
        XCTAssertThrowsError(try UsageSnapshot.decode(payload("101")))
        XCTAssertThrowsError(try UsageSnapshot.decode(payload(schema: 2)))
    }
    func testConnectionRejectsInsecureOrAmbiguousAddress() {
        let key = String(repeating:"a",count:32)
        XCTAssertThrowsError(try BridgeConnection(endpoint:"http://example.com",token:key))
        XCTAssertThrowsError(try BridgeConnection(endpoint:"https://user:password@example.com",token:key))
        XCTAssertThrowsError(try BridgeConnection(endpoint:"https://example.com?key=x",token:key))
        XCTAssertNoThrow(try BridgeConnection(endpoint:"https://usage.example.com",token:key))
    }
    func testPushEnvironmentUsesProvisioningProfileInsteadOfBuildMode() throws {
        for (entitlement, expected) in [("development", "sandbox"), ("production", "production")] {
            let plist = try PropertyListSerialization.data(fromPropertyList: ["Entitlements": ["aps-environment": entitlement]], format: .xml, options: 0)
            XCTAssertEqual(PushEnvironment.environment(profile: Data([0,1,2]) + plist + Data([0,1,2])), expected)
        }
        XCTAssertEqual(PushEnvironment.environment(profile: nil), "production")
    }

}
