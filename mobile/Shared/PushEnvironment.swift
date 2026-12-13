import Foundation

enum PushEnvironment {
    static var current: String {
        #if targetEnvironment(simulator)
        return "sandbox"
        #else
        // Release builds signed for local development still use APNs sandbox.
        // App Store installations have no embedded development provisioning profile.
        let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
        return environment(profile: url.flatMap { try? Data(contentsOf: $0) })
        #endif
    }
    static func environment(profile: Data?) -> String {
        guard let profile else { return "production" }
        guard let start = profile.range(of: Data("<?xml".utf8)),
              let end = profile.range(of: Data("</plist>".utf8), in: start.lowerBound..<profile.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: profile.subdata(in: start.lowerBound..<end.upperBound), options: [], format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              let environment = entitlements["aps-environment"] as? String else { return "sandbox" }
        return environment == "production" ? "production" : "sandbox"
    }
}
