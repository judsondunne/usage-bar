import Foundation

/// Installation discovery is independent of running chats and sign-in state.
enum ProviderSelection {
    static let names = ["Claude", "Codex"]
    static func available(home: String = NSHomeDirectory(), exists: (String) -> Bool = FileManager.default.fileExists(atPath:)) -> [String] {
        let paths = [
            "Claude": ["/Applications/Claude.app", "\(home)/Applications/Claude.app", "\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"],
            "Codex": ["/Applications/Codex.app", "\(home)/Applications/Codex.app", "\(home)/.local/bin/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
        ]
        return names.filter { name in paths[name]!.contains(where: exists) }
    }
    static func visible(available: [String], hidden: [String]) -> [String] {
        let selected = available.filter { !hidden.contains($0) }
        // Keep setup reachable if stored preferences refer to an old installation.
        return selected.isEmpty ? available : selected
    }
}
