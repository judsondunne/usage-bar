import Foundation

@main
struct ProviderSelectionTests {
    static func main() {
        func available(_ paths: [String]) -> [String] {
            ProviderSelection.available(home: "/test", exists: { paths.contains($0) })
        }
        assert(available([]).isEmpty)
        assert(available(["/Applications/Claude.app"]) == ["Claude"])
        assert(available(["/Applications/Codex.app"]) == ["Codex"])
        assert(available(["/Applications/Codex.app", "/Applications/Claude.app"]) == ["Claude", "Codex"])
        assert(available(["/test/.local/bin/claude"]) == ["Claude"])
        assert(available(["/test/.local/bin/codex"]) == ["Codex"])
        assert(available(["/test/Applications/Codex.app"]) == ["Codex"])
        assert(ProviderSelection.visible(available: ["Claude", "Codex"], hidden: ["Codex"]) == ["Claude"])
        assert(ProviderSelection.visible(available: ["Claude", "Codex"], hidden: ["Claude"]) == ["Codex"])
        assert(ProviderSelection.visible(available: ["Codex"], hidden: ["Codex"]) == ["Codex"])
        assert(ProviderSelection.visible(available: [], hidden: ["Claude", "Codex"]).isEmpty)
        print("PASS: provider discovery and selection (neither, either, both, CLI-only, user applications, stale preferences)")
    }
}
