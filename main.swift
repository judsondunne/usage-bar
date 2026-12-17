import AppKit
import ServiceManagement
import SwiftUI

// MARK: - Model

struct Window {
    var percent: Double
    var resetsAt: Date?
    /// Unused allowance about to vanish: under 80% used with the reset inside `lead`.
    func useItUp(_ lead: TimeInterval) -> Bool {
        guard let r = resetsAt?.timeIntervalSinceNow else { return false }
        return r > 0 && r <= lead && percent < 80
    }
}
let leadFive: TimeInterval = 3600, leadWeek: TimeInterval = 86400

struct Provider {
    let name: String
    var model: String
    let italicModel: Bool
    let iconName: String
    var fiveHour: Window?
    var week: Window?
    var updated: Date?
    var error: String?
    var problem: UsageProblem?
    var stale: Bool { updated.map { Date().timeIntervalSince($0) > 900 } ?? false }
}

// MARK: - Talking to the official CLIs (they handle their own sign-in; this app never sees a token)

enum CLI {
    /// Sends newline-delimited JSON to a process and returns the first JSON reply `match` accepts.
    static func ask(_ exe: String, _ args: [String], _ lines: [String], timeout: TimeInterval = 30,
                    match: @escaping ([String: Any]) -> [String: Any]?) -> [String: Any]? {
        let p = Process(), inP = Pipe(), outP = Pipe()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let home = NSHomeDirectory()
        p.environment = ["HOME": home, "USER": NSUserName(), "LANG": "en_US.UTF-8", "DISABLE_AUTOUPDATER": "1",
                         "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:\(home)/.local/bin"]
        p.currentDirectoryURL = workDir
        p.standardInput = inP; p.standardOutput = outP; p.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0), lock = NSLock()
        var buf = Data(), found: [String: Any]?, finished = false
        outP.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            lock.lock(); defer { lock.unlock() }
            if finished { return }
            if d.isEmpty { finished = true; done.signal(); return }
            buf.append(d)
            while let nl = buf.firstIndex(of: 10) {
                let line = buf.subdata(in: buf.startIndex..<nl)
                buf.removeSubrange(buf.startIndex...nl)
                if let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let r = match(o) {
                    found = r; finished = true; done.signal(); return
                }
            }
        }
        do { try p.run() } catch { outP.fileHandleForReading.readabilityHandler = nil; return nil }
        try? inP.fileHandleForWriting.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
        _ = done.wait(timeout: .now() + timeout)
        outP.fileHandleForReading.readabilityHandler = nil
        try? inP.fileHandleForWriting.close()
        let deadline = Date().addingTimeInterval(1.5)
        while p.isRunning && Date() < deadline { usleep(50_000) }
        if p.isRunning { p.terminate(); usleep(500_000) }
        if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        p.waitUntilExit()
        lock.lock(); defer { lock.unlock() }
        return found
    }

    static let workDir: URL = {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("UsageBar")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    static func first(_ paths: [String]) -> String? { paths.first { FileManager.default.isExecutableFile(atPath: $0) } }

    /// Runs a short command and returns its standard output, or nil if it can't start or takes too long.
    static func output(_ exe: String, _ args: [String], timeout: TimeInterval = 15) -> Data? {
        let p = Process(), outP = Pipe()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let home = NSHomeDirectory()
        p.environment = ["HOME": home, "USER": NSUserName(), "LANG": "en_US.UTF-8", "DISABLE_AUTOUPDATER": "1",
                         "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:\(home)/.local/bin"]
        p.currentDirectoryURL = workDir
        p.standardInput = FileHandle.nullDevice; p.standardOutput = outP; p.standardError = FileHandle.nullDevice
        let done = DispatchGroup()
        done.enter(); p.terminationHandler = { _ in done.leave() }
        do { try p.run() } catch { return nil }
        var data = Data()
        done.enter()
        DispatchQueue.global(qos: .utility).async { data = outP.fileHandleForReading.readDataToEndOfFile(); done.leave() }
        if done.wait(timeout: .now() + timeout) == .timedOut { p.terminate(); return nil }
        // No exit-status check: `claude auth status` exits 1 when signed out, and that output is what we need.
        return data
    }
}

func parseISO(_ s: String?) -> Date? {
    guard let s else { return nil }
    return ISO8601DateFormatter().date(from: s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression))
}

enum ClaudeSource {
    static var executable: String? { CLI.first(["\(NSHomeDirectory())/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]) }

    /// Usage, or the reason there is none.
    static func fetch() -> ((Window, Window)?, UsageProblem?) {
        guard let exe = executable else { return (nil, .notInstalled) }
        let r = CLI.ask(exe, ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                              "--strict-mcp-config", "--setting-sources", "", "--no-session-persistence"],
                        [#"{"type":"control_request","request_id":"i","request":{"subtype":"initialize"}}"#,
                         #"{"type":"control_request","request_id":"u","request":{"subtype":"get_usage"}}"#]) { o in
            guard let a = o["response"] as? [String: Any], a["request_id"] as? String == "u" else { return nil }
            return a["response"] as? [String: Any] ?? [:]
        }
        if let problem = UsageStatus.claudeProblem(reply: r, loggedIn: {
            CLI.output(exe, ["auth", "status", "--json"]).flatMap(UsageStatus.loggedIn(authStatusJSON:))
        }) { return (nil, problem) }
        guard let limits = r?["rate_limits"] as? [String: Any] else { return (nil, .noReply) }
        func win(_ k: String) -> Window {
            let d = limits[k] as? [String: Any]
            return Window(percent: (d?["utilization"] as? NSNumber)?.doubleValue ?? 0, resetsAt: parseISO(d?["resets_at"] as? String))
        }
        return ((win("five_hour"), win("seven_day")), nil)
    }

    /// The model used most recently in Claude Code, e.g. "Opus 5.5".
    static func model() -> String? {
        let fm = FileManager.default, root = URL(fileURLWithPath: NSHomeDirectory() + "/.claude/projects")
        var files: [(URL, Date)] = []
        for dir in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] where f.pathExtension == "jsonl" {
                files.append((f, (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast))
            }
        }
        let re = try! NSRegularExpression(pattern: #""model":"claude-([a-z]+)-(\d+)(?:-(\d{1,2}))?(?=["\-\[])"#)
        for (f, _) in files.sorted(by: { $0.1 > $1.1 }).prefix(5) {
            guard let h = try? FileHandle(forReadingFrom: f) else { continue }
            defer { try? h.close() }
            let size = (try? h.seekToEnd()) ?? 0
            try? h.seek(toOffset: size > 400_000 ? size - 400_000 : 0)
            let s = String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self), ns = s as NSString
            guard let m = re.matches(in: s, range: NSRange(location: 0, length: ns.length)).last else { continue }
            let minor = m.range(at: 3).location == NSNotFound ? "" : "." + ns.substring(with: m.range(at: 3))
            return ns.substring(with: m.range(at: 1)).capitalized + " " + ns.substring(with: m.range(at: 2)) + minor
        }
        return nil
    }
}

enum CodexSource {
    static func fetch() -> (Window, Window)? {
        guard let exe = CLI.first(["/Applications/Codex.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
                                   "/Applications/Codex.app/Contents/Resources/codex", "\(NSHomeDirectory())/Applications/Codex.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex", "\(NSHomeDirectory())/.local/bin/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]) else { return nil }
        let r = CLI.ask(exe, ["app-server"],
                        [#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"usagebar","version":"1.0"}}}"#,
                         #"{"method":"initialized"}"#, #"{"id":2,"method":"account/rateLimits/read"}"#]) { o in
            guard (o["id"] as? NSNumber)?.intValue == 2 else { return nil }
            return o["result"] as? [String: Any] ?? [:]
        }
        guard let rl = r?["rateLimits"] as? [String: Any] else { return nil }
        var five = Window(percent: 0), week = Window(percent: 0)
        for k in ["primary", "secondary"] {
            guard let d = rl[k] as? [String: Any] else { continue }
            let w = Window(percent: (d["usedPercent"] as? NSNumber)?.doubleValue ?? 0,
                           resetsAt: (d["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) })
            if ((d["windowDurationMins"] as? NSNumber)?.intValue ?? 300) >= 1440 { week = w } else { five = w }
        }
        return (five, week)
    }

    /// "gpt-6.1-sol" in config.toml becomes "6.1-Sol".
    static func model() -> String? {
        guard let t = try? String(contentsOfFile: NSHomeDirectory() + "/.codex/config.toml", encoding: .utf8) else { return nil }
        for line in t.split(separator: "\n") {
            if line.hasPrefix("[") { break }
            let kv = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"")) }
            if kv.count == 2, kv[0] == "model" {
                return kv[1].replacingOccurrences(of: "gpt-", with: "").split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: "-")
            }
        }
        return nil
    }
}

/// One rounded unit, so it reads at a glance: "46m", "2h", "5d".
func countdown(_ d: Date?) -> String {
    guard let m = d.map({ $0.timeIntervalSinceNow / 60 }) else { return "–" }
    if m <= 0 { return "now" }
    if m < 60 { return "\(max(1, min(59, Int(m.rounded()))))m" }
    if m < 1440 { return "\(Int((m / 60).rounded()))h" }
    return "\(Int((m / 1440).rounded()))d"
}

// MARK: - Drawing

enum Style {
    static func rgb(_ h: UInt32) -> NSColor { NSColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1) }
    // Follows the menu bar: light text over dark wallpapers, dark text over bright ones.
    static var dark: Bool { NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
    static var title: NSColor { dark ? .white : .black }
    static var text: NSColor { dark ? rgb(0xE6DFD3) : rgb(0x2E2A26) }
    static var track: NSColor { dark ? NSColor(white: 1, alpha: 0.30) : NSColor(white: 0, alpha: 0.22) }
    static var green: NSColor { dark ? rgb(0x52F52A) : rgb(0x14860A) }
    static var amber: NSColor { dark ? rgb(0xFFC21A) : rgb(0xA86500) }
    static var red: NSColor { dark ? rgb(0xFF453A) : rgb(0xC8150B) }
    static var nudge: NSColor { dark ? rgb(0x4FE6FF) : rgb(0x0062C4) }
    static func color(_ p: Double) -> NSColor { p >= 90 ? red : p >= 75 ? amber : green }
}

enum Panel {
    static let h: CGFloat = 28, gap: CGFloat = 4
    // column x positions inside one panel
    static let icon: CGFloat = 20, xName: CGFloat = 30, barW: CGFloat = 32
    /// 0 = everything, 1 = no names. Picked by how much room is left beside the notch. Time left always shows.
    static var level = 0
    static var xBar: CGFloat { level == 1 ? 48 : 88 }
    static var xPct: CGFloat { xBar + 36 }
    static var xTime: CGFloat { xBar + 63 }
    static func width(_ l: Int) -> CGFloat { [180, 140][l] }
    static var w: CGFloat { width(level) }
    static func total(_ l: Int, count: Int = 2) -> CGFloat { width(l) * CGFloat(count) + gap * CGFloat(max(0, count - 1)) }

    static func text(_ s: String, _ x: CGFloat, midY: CGFloat, _ font: NSFont, _ c: NSColor, skew: CGFloat = 0, maxW: CGFloat = 200, right: CGFloat? = nil) {
        var a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: c]
        if skew > 0 { a[.obliqueness] = skew }
        var f = font
        while (s as NSString).size(withAttributes: a).width > maxW, f.pointSize > 7 {
            f = NSFont(descriptor: f.fontDescriptor, size: f.pointSize - 0.25)!; a[.font] = f
        }
        let width = (s as NSString).size(withAttributes: a).width
        let base = midY - f.capHeight / 2
        (s as NSString).draw(at: NSPoint(x: right.map { $0 - width } ?? x, y: base + f.descender), withAttributes: a)
    }

    static func row(_ label: String, _ w: Window?, _ x0: CGFloat, _ y: CGFloat, _ lead: TimeInterval,
                    value: String? = nil, reset: Date? = nil, inset: CGFloat = 0) {
        let xBar = Self.xBar + inset, xPct = Self.xPct + inset, xTime = Self.xTime + inset
        let p = min(max(w?.percent ?? 0, 0), 100), c = Style.color(p)
        text(label, 0, midY: y, .systemFont(ofSize: 8.5, weight: .semibold), Style.text, right: x0 + xBar - 4)
        let bh: CGFloat = 4.5, r = NSRect(x: x0 + xBar, y: y - bh / 2, width: barW, height: bh)
        Style.track.setFill(); NSBezierPath(roundedRect: r, xRadius: bh / 2, yRadius: bh / 2).fill()
        if w != nil {
            let fw = max(bh, barW * p / 100)
            c.setFill(); NSBezierPath(roundedRect: NSRect(x: r.minX, y: r.minY, width: fw, height: bh), xRadius: bh / 2, yRadius: bh / 2).fill()
        }
        text(value ?? (w == nil ? "–" : "\(Int(p.rounded()))%"), x0 + xPct, midY: y - 0.6, .monospacedDigitSystemFont(ofSize: 9.5, weight: .bold), w == nil ? Style.text : c, maxW: 26)
        let hot = w?.useItUp(lead) ?? false
        let timeWidth = inset == 0 ? w0Time : min(w0Time, Self.w - xTime - 4)
        text(w == nil && reset == nil ? "" : countdown(w?.resetsAt ?? reset), x0 + xTime, midY: y, .monospacedDigitSystemFont(ofSize: 9.5, weight: hot ? .heavy : .semibold), hot ? Style.nudge : Style.text, maxW: timeWidth)
    }
    static let w0Time: CGFloat = 27

    /// Frosted glass: translucent body, soft sheen, bright rim that catches light at the top.
    static func glass(_ r: NSRect) {
        let d = Style.dark, rad: CGFloat = 9
        func white(_ a: CGFloat) -> NSColor { NSColor(white: 1, alpha: a) }
        let body = NSBezierPath(roundedRect: r, xRadius: rad, yRadius: rad)
        NSGradient(colors: d ? [white(0.10), white(0.12), white(0.22)] : [white(0.34), white(0.38), white(0.58)],
                   atLocations: [0, 0.5, 1], colorSpace: .sRGB)!.draw(in: body, angle: 90)
        let ctx = NSGraphicsContext.current!
        ctx.saveGraphicsState()
        body.appendRoundedRect(r.insetBy(dx: 0.75, dy: 0.75), xRadius: rad - 0.75, yRadius: rad - 0.75)
        body.windingRule = .evenOdd; body.addClip()
        NSGradient(colors: [white(0.22), white(0.10), white(d ? 0.55 : 0.9)], atLocations: [0, 0.45, 1], colorSpace: .sRGB)!.draw(in: r, angle: 80)
        ctx.restoreGraphicsState()
    }

    static func drawIcon(_ name: String, at x0: CGFloat = 0) {
        NSGraphicsContext.current?.imageInterpolation = .high
        NSImage(named: name)?.draw(in: NSRect(x: x0 + 4, y: (h - icon) / 2, width: icon, height: icon))
    }

    static func draw(_ p: Provider, at x0: CGFloat) {
        glass(NSRect(x: x0, y: 0, width: w, height: h))
        let ctx = NSGraphicsContext.current!
        ctx.saveGraphicsState(); if p.stale { ctx.cgContext.setAlpha(0.5) }
        drawIcon(p.iconName, at: x0)
        let top = h / 2 + 5.75, bot = h / 2 - 5.75
        if level == 0 {
        text(p.name, x0 + xName, midY: top - 0.4, .systemFont(ofSize: 10, weight: .bold), Style.title, maxW: 38)
        if p.problem?.needsSignIn == true {
            text("Sign in", x0 + xName, midY: bot, .systemFont(ofSize: 8.5, weight: .bold), Style.nudge, maxW: 37)
        } else {
            text(p.model, x0 + xName, midY: bot, .systemFont(ofSize: 8.5, weight: .medium), Style.text, skew: p.italicModel ? 0.18 : 0, maxW: 37)
        }
        }
        row("5h", p.fiveHour, x0, top, leadFive); row("wk", p.week, x0, bot, leadWeek)
        ctx.restoreGraphicsState()
    }

    static func image(_ ps: [Provider]) -> NSImage {
        let size = NSSize(width: w * CGFloat(ps.count) + gap * CGFloat(ps.count - 1), height: h)
        let im = NSImage(size: size, flipped: false) { _ in
            for (i, p) in ps.enumerated() { draw(p, at: CGFloat(i) * (w + gap)) }
            return true
        }
        im.isTemplate = false
        return im
    }
}

// MARK: - App

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let cursorBar = CursorBar()
    var item: NSStatusItem!
    let dashboard = SessionDashboard()
    var sessionPanel: NSPanel?
    var outsideClick: Any?
    var localClick: Any?
    var panelTimer: Timer?
    var claude = Provider(name: "Claude", model: "", italicModel: true, iconName: "claude")
    var codex = Provider(name: "Codex", model: "", italicModel: false, iconName: "codex")
    var availableNames: [String] { ProviderSelection.available() }
    var visibleProviders: [Provider] {
        let names = ProviderSelection.visible(available: availableNames, hidden: UserDefaults.standard.stringArray(forKey: "hiddenProviders") ?? [])
        return [claude, codex].filter { names.contains($0.name) }
    }
    func toggleProvider(_ name: String) {
        var hidden = UserDefaults.standard.stringArray(forKey: "hiddenProviders") ?? []
        if visibleProviders.contains(where: { $0.name == name }) {
            guard visibleProviders.count > 1 else { return }
            hidden.append(name)
        } else { hidden.removeAll { $0 == name } }
        UserDefaults.standard.set(hidden, forKey: "hiddenProviders")
        redraw(); refresh()
    }
    var lastShrink = Date.distantPast, busy = false, lastPoll = Date.distantPast
    /// Set when the user starts signing in, so usage is re-checked every tick until it works.
    var signInStarted: Date?
    let queue = DispatchQueue(label: "usage", attributes: .concurrent)

    func applicationDidFinishLaunching(_ n: Notification) {
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").filter { $0 != .current }
        if !others.isEmpty { NSApp.terminate(nil); return }
        // Stay leftmost so a tight menu bar shrinks this item instead of hiding Wi-Fi or Focus.
        UserDefaults.standard.set(1500, forKey: "NSStatusItem Preferred Position UsageBar")
        item = NSStatusBar.system.statusItem(withLength: Panel.total(0))
        item.autosaveName = "UsageBar"
        item.button?.imagePosition = .imageOnly
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        let d = UserDefaults.standard
        if !d.bool(forKey: "didRegisterLogin") { try? SMAppService.mainApp.register(); d.set(true, forKey: "didRegisterLogin") }
        redraw(); refresh()
        cursorBar.willOpen = { [weak self] in self?.closePanel() }
        cursorBar.start()
        if CommandLine.arguments.contains("--show-cursor") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.cursorBar.toggle() } }
        if CommandLine.arguments.contains("--show-panel") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.togglePanel() } }
        let t = Timer(timeInterval: 20, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 3; RunLoop.main.add(t, forMode: .common)
        let ft = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.fit() }
        ft.tolerance = 0.5; RunLoop.main.add(ft, forMode: .common)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self?.refresh() }
        }
    }

    func tick() {
        redraw()
        if let s = signInStarted, claude.problem?.needsSignIn != true || Date().timeIntervalSince(s) > 600 { signInStarted = nil }
        if Date().timeIntervalSince(lastPoll) > (signInStarted == nil ? 120 : 15) { refresh() }
    }

    /// Opens Terminal on Claude Code's own sign-in, by full path so it works when the CLI isn't on PATH.
    @objc func signInToClaude() {
        closePanel()
        guard let exe = ClaudeSource.executable else { return }
        let script = CLI.workDir.appendingPathComponent("Sign in to Claude Code.command")
        do {
            try UsageStatus.signInScript(executable: exe).write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        } catch { NSAlert(error: error).runModal(); return }
        signInStarted = Date()
        NSWorkspace.shared.open(script)
    }

    /// macOS hides a menu bar item that would run under the notch, so shrink instead.
    func fit() {
        guard let win = item.button?.window, let left = NSScreen.screens.first(where: { $0.auxiliaryTopRightArea != nil })?.auxiliaryTopRightArea,
              win.frame.maxX > left.minX, win.frame.minX < left.maxX, win.frame.maxY >= left.minY else { return }
        let pad = max(win.frame.width - item.length, 16), mine = win.frame.minX
        // Whatever sits between the notch and us (e.g. the screen-sharing pill) needs its room too.
        let others = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).reduce(CGFloat(0)) { sum, w in
            guard w[kCGWindowLayer as String] as? Int == 25, let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = b["X"], let bw = b["Width"], x >= left.minX, x + bw <= mine + 1 else { return sum }
            return sum + bw
        }
        let room = win.frame.maxX - left.minX - others
        let l = (0...1).first { Panel.total($0, count: visibleProviders.count) + pad <= room } ?? 1
        if l < Panel.level, Date().timeIntervalSince(lastShrink) < 30 { return }
        if l != Panel.level { if l > Panel.level { lastShrink = Date() }; Panel.level = l; item.length = Panel.total(l, count: visibleProviders.count); redraw() }
    }

    @objc func refresh() {
        if busy { return }
        busy = true; lastPoll = Date(); redraw()
        let g = DispatchGroup()
        if visibleProviders.contains(where: { $0.name == "Claude" }) { queue.async(group: g) {
            let (u, problem) = ClaudeSource.fetch(), m = ClaudeSource.model()
            DispatchQueue.main.async { Self.apply(u, problem, m, &self.claude, "Couldn't read Claude usage (is Claude Code signed in?)"); self.redraw() }
        } }
        if visibleProviders.contains(where: { $0.name == "Codex" }) { queue.async(group: g) {
            let u = CodexSource.fetch(), m = CodexSource.model()
            DispatchQueue.main.async { Self.apply(u, nil, m, &self.codex, "Couldn't read Codex usage (is Codex signed in?)"); self.redraw() }
        } }
        g.notify(queue: .main) { self.busy = false }
    }

    static func apply(_ u: (Window, Window)?, _ problem: UsageProblem?, _ m: String?, _ p: inout Provider, _ err: String) {
        if let m { p.model = m }
        if let u { p.fiveHour = u.0; p.week = u.1; p.updated = Date(); p.error = nil; p.problem = nil }
        else { p.problem = problem ?? .noReply; p.error = problem?.message(p.name) ?? err }
    }

    func redraw() {
        let providers = visibleProviders
        if dashboard.providers.map(\.name) != providers.map(\.name) { closePanel() }
        dashboard.providers = providers
        dashboard.availableNames = availableNames
        item.length = providers.isEmpty ? 44 : Panel.total(Panel.level, count: providers.count)
        item.button?.image = providers.isEmpty ? NSImage(systemSymbolName: "gauge.with.dots.needle.50percent", accessibilityDescription: "Usage Bar setup") : Panel.image(providers)
        item.button?.setAccessibilityLabel(providers.isEmpty ? "Usage Bar. Install Claude Code or Codex to get started." : providers.map { $0.problem?.needsSignIn == true ? "\($0.name): sign in needed" : "\($0.name): 5 hour \(Int($0.fiveHour?.percent ?? 0)) percent, week \(Int($0.week?.percent ?? 0)) percent" }.joined(separator: ". "))
    }

    @objc func togglePanel() {
        cursorBar.close()
        if sessionPanel?.isVisible == true { closePanel(); return }
        guard let button = item.button, let window = button.window else { return }
        guard !visibleProviders.isEmpty else {
            let menu = NSMenu()
            menu.addItem(NSMenuItem(title: "Install Claude Code or Codex to get started", action: nil, keyEquivalent: ""))
            let refreshItem = NSMenuItem(title: "Check Again", action: #selector(refresh), keyEquivalent: "r"); refreshItem.target = self; menu.addItem(refreshItem)
            let quitItem = NSMenuItem(title: "Quit Usage Bar", action: #selector(quit), keyEquivalent: "q"); quitItem.target = self; menu.addItem(quitItem)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: button)
            return
        }
        dashboard.refresh()
        let screen = window.screen ?? NSScreen.main!
        let width = min(Panel.total(Panel.level, count: visibleProviders.count), screen.visibleFrame.width - 24)
        let height = sessionPanelHeight
        let panel = SessionWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                                  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.level = .popUpMenu; panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: SessionPanelView(model: dashboard,
            refresh: { [weak self] in self?.refresh(); self?.dashboard.refresh() },
            close: { [weak self] in self?.closePanel() },
            login: { [weak self] in self?.toggleLogin() }, quit: { [weak self] in self?.quit() },
            open: { [weak self] session in self?.openSession(session) },
            signIn: { [weak self] in self?.signInToClaude() },
            toggleProvider: { [weak self] name in self?.toggleProvider(name) }))
        let trigger = window.convertToScreen(button.convert(button.bounds, to: nil))
        let x = trigger.midX - width / 2
        panel.setFrameOrigin(NSPoint(x: x, y: trigger.minY - height - 8))
        sessionPanel = panel
        dashboard.onUpdate = { [weak self] in self?.resizeSessionPanel() }
        panel.orderFrontRegardless(); panel.makeKey()
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.closePanel() }
        localClick = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            if event.type == .keyDown && event.keyCode == 53 { self?.closePanel(); return nil }
            if event.type != .keyDown, let p = self?.sessionPanel, event.window !== p, event.window !== self?.item.button?.window { self?.closePanel() }
            return event
        }
        panelTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.dashboard.refresh() }
    }

    func openSession(_ session: LiveSession) {
        guard let url = session.destination else { return }
        closePanel()
        if !NSWorkspace.shared.open(url) {
            let alert = NSAlert()
            alert.messageText = "Couldn't open \(session.provider)"
            alert.informativeText = "Make sure \(session.provider) is installed, then try this session again."
            alert.runModal()
        }
    }

    var sessionPanelHeight: CGFloat {
        let rows = max(1, visibleProviders.map { provider in dashboard.sessions.filter { $0.provider == provider.name }.count }.max() ?? 0)
        let notice: CGFloat = visibleProviders.contains { $0.error != nil } ? 40 : 0
        return CGFloat(88 + min(rows, 6) * 38) + notice
    }

    func resizeSessionPanel() {
        guard let panel = sessionPanel else { return }
        var frame = panel.frame
        let top = frame.maxY
        frame.size.height = sessionPanelHeight
        frame.origin.y = top - frame.height
        panel.setFrame(frame, display: true)
    }

    func closePanel() {
        panelTimer?.invalidate(); panelTimer = nil
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }; outsideClick = nil
        if let localClick { NSEvent.removeMonitor(localClick) }; localClick = nil
        sessionPanel?.orderOut(nil); sessionPanel = nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let tf = DateFormatter(); tf.dateFormat = "EEE h:mm a"
        func info(_ s: String) { let i = NSMenuItem(title: s, action: nil, keyEquivalent: ""); i.isEnabled = false; menu.addItem(i) }
        for p in [claude, codex] {
            menu.addItem(.sectionHeader(title: [p.name, p.model].filter { !$0.isEmpty }.joined(separator: " · ")))
            for (l, w, lead) in [("5-hour", p.fiveHour, leadFive), ("Weekly", p.week, leadWeek)] {
                guard let w else { continue }
                info("\(l): \(Int(w.percent.rounded()))% used" + (w.resetsAt.map { ", resets \(tf.string(from: $0))" } ?? ""))
                if w.useItUp(lead) { info("⚡ \(Int((100 - w.percent).rounded()))% left to use before it resets in \(countdown(w.resetsAt))") }
            }
            if let u = p.updated { info("Updated \(tf.string(from: u))") }
            if let e = p.error { info(e) }
            menu.addItem(.separator())
        }
        func act(_ s: String, _ sel: Selector, _ k: String = "") -> NSMenuItem { let i = NSMenuItem(title: s, action: sel, keyEquivalent: k); i.target = self; menu.addItem(i); return i }
        _ = act("Refresh Now", #selector(refresh), "r")
        act("Open at Login", #selector(toggleLogin)).state = SMAppService.mainApp.status == .enabled ? .on : .off
        _ = act("Quit Usage Bar", #selector(quit), "q")
    }

    @objc func toggleLogin() {
        let s = SMAppService.mainApp
        do { if s.status == .enabled { try s.unregister() } else { try s.register() } } catch { NSAlert(error: error).runModal() }
    }
    @objc func quit() { NSApp.terminate(nil) }
}

signal(SIGPIPE, SIG_IGN)
let app = NSApplication.shared
if let i = CommandLine.arguments.firstIndex(of: "--render"), CommandLine.arguments.count > i + 1 {
    // --demo "pct,mins ×4" (Claude 5h, Claude wk, Codex 5h, Codex wk) renders scripted values for marketing shots.
    // Live data, drawn to a PNG at 6x, for checking the look without the menu bar.
    var c = Provider(name: "Claude", model: "", italicModel: true, iconName: "claude")
    var x = Provider(name: "Codex", model: "", italicModel: false, iconName: "codex")
    if let k = CommandLine.arguments.firstIndex(of: "--demo") {
        let v = CommandLine.arguments[k + 1].split(separator: ",").map { Double($0)! }
        func win(_ i: Int) -> Window { Window(percent: v[i], resetsAt: Date().addingTimeInterval(v[i + 1] * 60 + 30)) }
        c.model = "Opus 5.5"; x.model = "6.1-Sol"
        c.fiveHour = win(0); c.week = win(2); x.fiveHour = win(4); x.week = win(6)
    } else {
        let (cu, cp) = ClaudeSource.fetch()
        App.apply(cu, cp, ClaudeSource.model(), &c, "claude failed"); App.apply(CodexSource.fetch(), nil, CodexSource.model(), &x, "codex failed")
    }
    for p in [c, x] { print(p.name, p.model, p.fiveHour as Any, p.week as Any, p.error ?? "ok") }
    if let l = CommandLine.arguments.firstIndex(of: "--level") { Panel.level = Int(CommandLine.arguments[l + 1])! }
    let im = Panel.image([c, x]), s: CGFloat = 12
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(im.size.width * s), pixelsHigh: Int(im.size.height * s), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = im.size
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let lightMode = CommandLine.arguments.contains("--light")
    if !CommandLine.arguments.contains("--clear") { NSGradient(colors: lightMode ? [.white, Style.rgb(0xBFD8F0)] : [Style.rgb(0x1B2A4A), Style.rgb(0x5A3A6E)])!.draw(in: NSRect(origin: .zero, size: im.size), angle: 0) }
    NSAppearance(named: lightMode ? .aqua : .darkAqua)!.performAsCurrentDrawingAppearance { im.draw(in: NSRect(origin: .zero, size: im.size)) }
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
    exit(0)
}
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
