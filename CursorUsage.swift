import Foundation
import SQLite3
import Security
import CommonCrypto
import LocalAuthentication

/// Cursor reports billing-cycle usage, not Claude/Codex's five-hour and weekly windows.
struct CursorUsage {
    let plan: String
    let percent: Double?
    let apiPercent: Double?
    let autoPercent: Double?
    let unlimited: Bool
    let startsAt: Date?
    let resetsAt: Date?
    let onDemandCents: Double?

    static func parse(_ data: Data) throws -> CursorUsage {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let individual = root["individualUsage"] as? [String: Any],
              let plan = individual["plan"] as? [String: Any] else { throw CursorFailure.unavailable }
        func number(_ value: Any?) -> Double? {
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
            return n.doubleValue
        }
        func percent(_ value: Any?) -> Double? { number(value).map { min(100, max(0, $0)) } }
        func date(_ value: Any?) -> Date? {
            guard let s = value as? String else { return nil }
            let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
        }
        let used = number(plan["used"]), limit = number(plan["limit"])
        let total = percent(plan["totalPercentUsed"]) ?? (limit.flatMap { cap in
            cap > 0 ? used.map { min(100, max(0, $0 / cap * 100)) } : nil
        })
        let unlimited = root["isUnlimited"] as? Bool ?? false
        guard total != nil || unlimited || percent(plan["apiPercentUsed"]) != nil || percent(plan["autoPercentUsed"]) != nil else { throw CursorFailure.unavailable }
        return CursorUsage(plan: (root["membershipType"] as? String ?? "Plan").capitalized,
                           percent: total, apiPercent: percent(plan["apiPercentUsed"]), autoPercent: percent(plan["autoPercentUsed"]),
                           unlimited: unlimited, startsAt: date(root["billingCycleStart"]), resetsAt: date(root["billingCycleEnd"]),
                           onDemandCents: (individual["onDemand"] as? [String: Any]).flatMap { number($0["used"]) })
    }

    func target(at now: Date) -> Double? {
        guard let start = startsAt, let end = resetsAt, end > start, now >= start, now < end else { return nil }
        return min(100, max(0, now.timeIntervalSince(start) / end.timeIntervalSince(start) * 100))
    }
}

enum CursorFailure: Error, LocalizedError {
    case signIn, permission, unavailable
    var errorDescription: String? {
        switch self {
        case .signIn: return "Open Cursor and sign in, then refresh."
        case .permission: return "Connect Cursor to read its saved sign-in."
        case .unavailable: return "Couldn't read Cursor usage. Try refreshing."
        }
    }
}

enum CursorAuth {
    /// Read-only. Never refreshes, changes, persists or logs Cursor's credentials.
    static func cookie(allowPrompt: Bool) throws -> String {
        let path = NSHomeDirectory() + "/Library/Application Support/Cursor/User/globalStorage/state.vscdb"
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { if db != nil { sqlite3_close(db) }; throw CursorFailure.signIn }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 1000)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT value FROM ItemTable WHERE key = 'cursorAuth/accessToken' LIMIT 1", -1, &statement, nil) == SQLITE_OK else { throw CursorFailure.unavailable }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW, let bytes = sqlite3_column_text(statement, 0) else { throw CursorFailure.signIn }
        var token = String(cString: bytes)
        let prefix = "cursor-safe-storage:v1:"
        if token.hasPrefix(prefix) {
            guard allowPrompt || UserDefaults.standard.bool(forKey: "cursorKeychainConnected") else { throw CursorFailure.permission }
            guard let encrypted = Data(base64Encoded: String(token.dropFirst(prefix.count))) else { throw CursorFailure.signIn }
            var password: Data?
            for account in ["Cursor Key", "Cursor"] {
                var result: CFTypeRef?
                let context = LAContext(); context.interactionNotAllowed = !allowPrompt
                let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: "Cursor Safe Storage", kSecAttrAccount as String: account,
                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
                    kSecUseAuthenticationContext as String: context,
                    // Cursor uses the legacy login keychain, which also needs this
                    // flag; LAContext alone can still block a background refresh.
                    kSecUseAuthenticationUI as String: allowPrompt ? kSecUseAuthenticationUIAllow : kSecUseAuthenticationUIFail]
                if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess { password = result as? Data; break }
            }
            guard let password else { throw CursorFailure.permission }
            token = try decrypt(encrypted, password: password)
            UserDefaults.standard.set(true, forKey: "cursorKeychainConnected")
        }
        return try cookie(token: token)
    }

    static func cookie(token: String, now: Date = Date()) throws -> String {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, token.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil else { throw CursorFailure.signIn }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload), let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sub = claims["sub"] as? String, let user = sub.split(separator: "|").last,
              user.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil,
              let exp = claims["exp"] as? Double, exp > now.timeIntervalSince1970 + 60 else { throw CursorFailure.signIn }
        return "WorkosCursorSessionToken=\(user)%3A%3A\(token)"
    }

    static func decrypt(_ encrypted: Data, password: Data) throws -> String {
        guard encrypted.starts(with: Data("v10".utf8)), encrypted.count > 3, (encrypted.count - 3) % 16 == 0 else { throw CursorFailure.signIn }
        var key = [UInt8](repeating: 0, count: 16)
        let salt = Array("saltysalt".utf8)
        let derived = password.withUnsafeBytes { p in salt.withUnsafeBufferPointer { s in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), p.baseAddress!.assumingMemoryBound(to: Int8.self), password.count,
                                s.baseAddress!, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003, &key, key.count)
        } }
        guard derived == kCCSuccess else { throw CursorFailure.signIn }
        let ciphertext = Array(encrypted.dropFirst(3)), iv = [UInt8](repeating: 32, count: 16)
        var output = [UInt8](repeating: 0, count: ciphertext.count + 16), count = 0
        let status = CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                             key, key.count, iv, ciphertext, ciphertext.count, &output, output.count, &count)
        guard status == kCCSuccess, let value = String(bytes: output.prefix(count), encoding: .utf8) else { throw CursorFailure.signIn }
        return value
    }
}

/// Credentials go only to Cursor's HTTPS endpoint. Do not follow redirects with the cookie.
private final class CursorRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
enum CursorClient {
    static func fetch(allowPrompt: Bool = false) async throws -> CursorUsage {
        let cookie = try CursorAuth.cookie(allowPrompt: allowPrompt)
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.httpShouldSetCookies = false; config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: config, delegate: CursorRedirectGuard(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: URL(string: "https://cursor.com/api/usage-summary")!)
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw CursorFailure.unavailable }
        if response.statusCode == 401 || response.statusCode == 403 { throw CursorFailure.signIn }
        guard response.statusCode == 200 else { throw CursorFailure.unavailable }
        return try CursorUsage.parse(data)
    }
}
