import Foundation
import CommonCrypto

@main
struct CursorUsageTests {
    static func main() throws {
        let sample = Data(#"{"billingCycleStart":"2026-12-01T00:00:00.000Z","billingCycleEnd":"2027-01-01T00:00:00Z","membershipType":"pro","individualUsage":{"plan":{"used":7,"limit":20,"totalPercentUsed":35,"apiPercentUsed":12.5,"autoPercentUsed":60},"onDemand":{"used":123}}}"#.utf8)
        let usage = try CursorUsage.parse(sample)
        assert(usage.percent == 35 && usage.apiPercent == 12.5 && usage.autoPercent == 60)
        assert(usage.plan == "Pro" && usage.onDemandCents == 123)
        assert(usage.target(at: usage.startsAt!.addingTimeInterval(usage.resetsAt!.timeIntervalSince(usage.startsAt!) / 2)) == 50)
        assert(usage.target(at: usage.resetsAt!) == nil)
        let ratio = try CursorUsage.parse(Data(#"{"individualUsage":{"plan":{"used":5,"limit":20}}}"#.utf8))
        assert(ratio.percent == 25 && ratio.apiPercent == nil)
        let unlimited = try CursorUsage.parse(Data(#"{"isUnlimited":true,"individualUsage":{"plan":{"limit":0}}}"#.utf8))
        assert(unlimited.unlimited && unlimited.percent == nil)
        for invalid in [#"{}"#, #"{"individualUsage":{"plan":{"used":0,"limit":0}}}"#, #"{"individualUsage":{"plan":{"totalPercentUsed":false}}}"#] {
            do { _ = try CursorUsage.parse(Data(invalid.utf8)); assertionFailure("Missing allowance must not become 0%") } catch {}
        }
        func token(sub: String, expires: Double) throws -> String {
            let data = try JSONSerialization.data(withJSONObject: ["sub": sub, "exp": expires])
            return "header." + data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") + ".signature"
        }
        let now = Date(timeIntervalSince1970: 1000)
        let valid = try token(sub: "auth0|user_test", expires: 2000)
        let cookie = try CursorAuth.cookie(token: valid, now: now)
        assert(cookie == "WorkosCursorSessionToken=user_test%3A%3A" + valid)
        for invalid in [try token(sub: "user_test", expires: 1050), try token(sub: "bad;cookie", expires: 2000), "not.a.jwt\r\nInjected:header"] {
            do { _ = try CursorAuth.cookie(token: invalid, now: now); assertionFailure("Invalid authentication accepted") } catch {}
        }
        // Fixed encrypted Chromium fixture; catches changes to salt, iterations, IV and padding.
        let encrypted = Data(base64Encoded: "djEwQTm+1l+c66nmzydFkKVhq5HsIXpbCV0ryRTJ8VI3x7k=")!
        let plaintext = try CursorAuth.decrypt(encrypted, password: Data("test-password".utf8))
        assert(plaintext == "fixture-only-token")
        // Invalid ciphertext must fail cleanly instead of returning a credential.
        do { _ = try CursorAuth.decrypt(encrypted, password: Data("wrong-password".utf8)); assertionFailure("Invalid ciphertext accepted") } catch {}
        print("PASS: Cursor billing-cycle percentages, unknown/unlimited allowances, pacing, token expiry and header validation")
    }
}
