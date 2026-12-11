import Foundation

@main
struct UsageStatusTests {
    static func main() {
        let limits: [String: Any] = ["rate_limits": ["five_hour": ["utilization": 12]], "subscription_type": "max"]
        // Signed-out reply, exactly as Claude Code sends it.
        let empty: [String: Any] = ["subscription_type": NSNull(), "rate_limits_available": false, "rate_limits": NSNull()]
        var asked = false
        assert(UsageStatus.claudeProblem(reply: limits, loggedIn: { asked = true; return false }) == nil)
        assert(!asked, "auth status is only checked when limits are missing")
        assert(UsageStatus.claudeProblem(reply: empty, loggedIn: { false }) == .signedOut)
        assert(UsageStatus.claudeProblem(reply: empty, loggedIn: { true }) == .noPlanLimits)
        assert(UsageStatus.claudeProblem(reply: empty, loggedIn: { nil }) == .noReply)
        assert(UsageStatus.claudeProblem(reply: nil, loggedIn: { false }) == .noReply)

        assert(UsageStatus.loggedIn(authStatusJSON: Data(#"{"loggedIn": false, "authMethod": "none"}"#.utf8)) == false)
        assert(UsageStatus.loggedIn(authStatusJSON: Data(#"{"loggedIn": true}"#.utf8)) == true)
        assert(UsageStatus.loggedIn(authStatusJSON: Data("not json".utf8)) == nil)

        assert(UsageProblem.signedOut.needsSignIn && !UsageProblem.noReply.needsSignIn)
        assert(UsageProblem.signedOut.message("Claude") == "Claude Code isn't signed in")

        let script = UsageStatus.signInScript(executable: "/Users/o'neil/.local/bin/claude")
        assert(script.contains(#"'/Users/o'\''neil/.local/bin/claude' auth login"#))
        assert(script.hasPrefix("#!/bin/zsh\n"))
        print("PASS: usage problems (limits, signed out, API key, no reply), auth status parsing, sign-in script quoting")
    }
}
