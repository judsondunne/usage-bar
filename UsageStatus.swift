import Foundation

/// Why a provider's usage couldn't be shown, so the app can say what to do instead of showing empty bars.
enum UsageProblem: Equatable {
    case notInstalled, signedOut, noPlanLimits, noReply

    var needsSignIn: Bool { self == .signedOut }

    func message(_ provider: String) -> String {
        switch self {
        case .notInstalled: return "\(provider)'s command line tool wasn't found"
        case .signedOut: return "\(provider) Code isn't signed in"
        case .noPlanLimits: return "This sign-in has no plan limits to show"
        case .noReply: return "Couldn't read \(provider) usage. Try Refresh."
        }
    }
}

enum UsageStatus {
    /// Classifies Claude Code's `get_usage` reply. `loggedIn` comes from `claude auth status` and is only
    /// consulted when the reply has no limits, because both a signed-out CLI and an API-key sign-in say
    /// `"rate_limits": null`.
    static func claudeProblem(reply: [String: Any]?, loggedIn: () -> Bool?) -> UsageProblem? {
        guard let reply else { return .noReply }
        if reply["rate_limits"] is [String: Any] { return nil }
        switch loggedIn() {
        case false?: return .signedOut
        case true?: return .noPlanLimits
        case nil: return .noReply
        }
    }

    /// Reads `claude auth status --json` output; nil when it can't be parsed.
    static func loggedIn(authStatusJSON data: Data) -> Bool? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return o["loggedIn"] as? Bool
    }

    /// A Terminal script that signs the CLI in by its full path, so it works even when the CLI isn't on PATH.
    static func signInScript(executable: String) -> String {
        let quoted = "'" + executable.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
        return """
        #!/bin/zsh
        clear
        \(quoted) auth login
        echo
        echo "Usage Bar will pick up your usage within a minute. You can close this window."

        """
    }
}
