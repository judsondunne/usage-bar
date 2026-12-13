import Foundation

struct UsageWindow: Codable, Identifiable, Equatable {
    let id: String
    let label: String
    let usedPercent: Double
    let resetsAt: Date
    let durationSeconds: Double
    var remainingPercent: Int { max(0, Int((100 - usedPercent).rounded())) }
}
struct PlatformUsage: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let status: String
    let updatedAt: Date?
    let windows: [UsageWindow]
    let message: String?
    func isFresh(at now: Date) -> Bool {
        guard status == "ok", let updatedAt else { return false }
        return now.timeIntervalSince(updatedAt) >= -30 && now.timeIntervalSince(updatedAt) <= 300
    }
}
struct UsageSnapshot: Codable, Equatable {
    let schemaVersion: Int
    let generatedAt: Date
    let providers: [PlatformUsage]
    var pushConfigured: Bool?
    static let empty = UsageSnapshot(schemaVersion: 1, generatedAt: .distantPast, providers: [], pushConfigured: false)
    static func decode(_ data: Data) throws -> UsageSnapshot {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer().decode(String.self)
            let fractional = ISO8601DateFormatter(); fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid timestamp"))
        }
        let snapshot = try decoder.decode(Self.self, from: data)
        guard snapshot.schemaVersion == 1, snapshot.providers.count <= 2,
              Set(snapshot.providers.map(\.id)).count == snapshot.providers.count,
              snapshot.providers.allSatisfy({ provider in
                  ["claude", "codex"].contains(provider.id) && provider.windows.count <= 2 &&
                  Set(provider.windows.map(\.id)).count == provider.windows.count &&
                  provider.windows.allSatisfy { ["fiveHour", "weekly"].contains($0.id) && $0.usedPercent.isFinite && (0...100).contains($0.usedPercent) && $0.durationSeconds.isFinite && $0.durationSeconds > 0 }
              }) else { throw SnapshotError.invalidData }
        return snapshot
    }
    enum SnapshotError: Error { case invalidData }
    static let preview: UsageSnapshot = {
        let now = Date()
        return UsageSnapshot(schemaVersion: 1, generatedAt: now, providers: [
            PlatformUsage(id: "claude", name: "Claude", status: "ok", updatedAt: now,
                windows: [UsageWindow(id: "fiveHour", label: "5h", usedPercent: 38, resetsAt: now.addingTimeInterval(5400), durationSeconds: 18000),
                          UsageWindow(id: "weekly", label: "Week", usedPercent: 57, resetsAt: now.addingTimeInterval(259200), durationSeconds: 604800)], message: nil),
            PlatformUsage(id: "codex", name: "Codex", status: "ok", updatedAt: now,
                windows: [UsageWindow(id: "fiveHour", label: "5h", usedPercent: 72, resetsAt: now.addingTimeInterval(10200), durationSeconds: 18000),
                          UsageWindow(id: "weekly", label: "Week", usedPercent: 43, resetsAt: now.addingTimeInterval(345600), durationSeconds: 604800)], message: nil)
        ], pushConfigured: false)
    }()
}
