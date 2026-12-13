import Foundation
import Security

struct BridgeConnection: Codable {
    let endpoint: URL
    let token: String
    init(endpoint: String, token: String) throws {
        guard let url = URL(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https", url.host != nil, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil, token.count >= 32,
              !token.contains(where: { $0.isWhitespace }) else { throw StoreError.invalidConnection }
        self.endpoint = url; self.token = token
    }
}
enum StoreError: LocalizedError {
    case invalidConnection, missingConnection, rejected, network, keychain(Int32), storage
    var errorDescription: String? {
        switch self {
        case .invalidConnection: "Enter an HTTPS bridge address and its connection key."
        case .missingConnection: "Connect your usage bridge first."
        case .rejected: "The connection key was rejected. Check the key in Settings."
        case .network: "Couldn't update usage. Your last check is still shown."
        case .keychain: "Couldn't save the connection securely on this device."
        case .storage: "Couldn't save the widget's shared snapshot."
        }
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // A configured bridge must answer directly; never forward its private key to a redirect.
        completionHandler(nil)
    }
}

enum UsageStore {
    static let group = "group.com.judsondunne.usagebar"
    static let widgetKind = "UsageBarWidget"
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 25
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()
    private static let service = "com.judsondunne.usagebar.bridge"
    private static var query: [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "connection"]
        if let group = Bundle.main.object(forInfoDictionaryKey: "SharedKeychainGroup") as? String { q[kSecAttrAccessGroup as String] = group }
        return q
    }
    static func connection() throws -> BridgeConnection {
        var q = query; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &value)
        guard status == errSecSuccess, let data = value as? Data else { throw StoreError.missingConnection }
        return try JSONDecoder().decode(BridgeConnection.self, from: data)
    }
    static func save(_ connection: BridgeConnection) throws {
        let data = try JSONEncoder().encode(connection)
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw StoreError.keychain(update) }
        var q = query; q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw StoreError.keychain(status) }
    }
    static func disconnect() {
        SecItemDelete(query as CFDictionary)
        if let file = snapshotURL { try? FileManager.default.removeItem(at: file) }
    }
    private static var snapshotURL: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?.appendingPathComponent("usage.json") }
    static func cached() -> UsageSnapshot {
        guard let url = snapshotURL, let data = try? Data(contentsOf: url) else { return .empty }
        return (try? UsageSnapshot.decode(data)) ?? .empty
    }
    static func saveSnapshot(_ data: Data) throws {
        _ = try UsageSnapshot.decode(data)
        guard let url = snapshotURL else { throw StoreError.storage }
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    private static func request(path: String, method: String = "GET", body: Data? = nil) throws -> URLRequest {
        let connection = try connection()
        let url = connection.endpoint.appendingPathComponent(path)
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.httpMethod = method; req.httpBody = body
        req.setValue("Bearer \(connection.token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return req
    }
    static func refresh() async throws -> UsageSnapshot {
        let (data, response) = try await session.data(for: request(path: "v1/usage"))
        guard let http = response as? HTTPURLResponse else { throw StoreError.network }
        guard http.statusCode != 401 else { throw StoreError.rejected }
        guard http.statusCode == 200, data.count < 65536 else { throw StoreError.network }
        let snapshot = try UsageSnapshot.decode(data)
        try saveSnapshot(data)
        return snapshot
    }
    static func revokePushRegistrations() async throws {
        let defaults = UserDefaults(suiteName: group)
        let tokens = ["alerts", "widgets"].compactMap { defaults?.data(forKey: "push." + $0) }
            .map { $0.map { String(format: "%02x", $0) }.joined() }
        let body = try JSONSerialization.data(withJSONObject: ["tokens": tokens])
        let (_, response) = try await session.data(for: request(path: "v1/devices", method: "DELETE", body: body))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw StoreError.network }
        for kind in ["alerts", "widgets"] { defaults?.removeObject(forKey: "push." + kind) }
    }
    static func register(token: Data, kind: String) async throws {
        let environment = PushEnvironment.current
        let data = try JSONSerialization.data(withJSONObject: ["token": token.map { String(format: "%02x", $0) }.joined(), "kind": kind, "environment": environment])
        let (_, response) = try await session.data(for: request(path: "v1/devices", method: "POST", body: data))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw StoreError.network }
    }
}
