import AppKit
import SwiftUI

final class CursorState: ObservableObject {
    @Published var usage: CursorUsage?
    @Published var error: String?
    @Published var loading = false
    @Published var updated: Date?
    var stale: Bool { updated.map { Date().timeIntervalSince($0) > 300 } ?? false }
}

/// A standard NSStatusItem cannot be pinned to the left of the notch. Use an
/// accessory panel there; use a normal status item on displays without a notch.
final class CursorBar: NSObject {
    let state = CursorState()
    private var bubble: NSPanel?
    private var fallback: NSStatusItem?
    private var detail: NSPanel?
    private var button: NSButton?
    private var timer: Timer?
    private var outside: Any?
    private var local: Any?
    private var observers: [NSObjectProtocol] = []
    private var lastFetch = Date.distantPast
    var willOpen: (() -> Void)?
    static var width: CGFloat { Panel.w }
    static func detailHeight(_ state: CursorState) -> CGFloat {
        state.usage == nil ? 168 : (width < 180 ? 280 : 256) + (state.error == nil ? 0 : 60)
    }
    private var installed: Bool {
        ["/Applications/Cursor.app", NSHomeDirectory() + "/Applications/Cursor.app"].contains { FileManager.default.fileExists(atPath: $0) }
    }

    func start() {
        layout(); refresh()
        timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.layout()
            if Date().timeIntervalSince(self.lastFetch) >= 120 { self.refresh() }
        }
        timer?.tolerance = 0.5
        RunLoop.main.add(timer!, forMode: .common)
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.close(); self?.layout() })
        for event in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: event, object: nil, queue: .main) { [weak self] _ in self?.close(); self?.layout() })
        }
    }

    func refresh(allowPrompt: Bool = false) {
        guard installed, !state.loading else { return }
        state.loading = true; lastFetch = Date(); redraw()
        Task.detached(priority: .utility) { [weak self] in
            guard let owner = self else { return }
            let result: Result<CursorUsage, Error>
            do { result = .success(try await CursorClient.fetch(allowPrompt: allowPrompt)) }
            catch { result = .failure(error) }
            await MainActor.run {
                owner.state.loading = false
                switch result {
                case .success(let usage): owner.state.usage = usage; owner.state.updated = Date(); owner.state.error = nil
                case .failure(let error): owner.state.error = (error as? CursorFailure)?.localizedDescription ?? "Couldn't reach Cursor. Try refreshing."
                }
                owner.redraw()
            }
        }
    }

    private func layout() {
        guard installed else { bubble?.orderOut(nil); fallback?.isVisible = false; close(); return }
        if let screen = NSScreen.screens.first(where: { $0.auxiliaryTopLeftArea != nil }), let safe = screen.auxiliaryTopLeftArea {
            if let fallback { NSStatusBar.system.removeStatusItem(fallback); self.fallback = nil; button = nil }
            if bubble == nil {
                let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                window.isOpaque = false; window.backgroundColor = .clear; window.hasShadow = false
                window.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
                window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
                window.hidesOnDeactivate = false; window.isMovable = false
                let b = NSButton(frame: NSRect(x: 0, y: 0, width: Self.width, height: Panel.h))
                b.isBordered = false; b.imagePosition = .imageOnly; b.setButtonType(.momentaryChange)
                b.target = self; b.action = #selector(toggle); b.sendAction(on: [.leftMouseUp, .rightMouseUp])
                window.contentView = b; button = b; bubble = window
            }
            let frame = NSRect(x: safe.maxX - Self.width - 8, y: safe.midY - Panel.h / 2, width: Self.width, height: Panel.h)
            if bubble?.frame != frame { bubble?.setFrame(frame, display: true); close() }
            // Respect full-screen menu-bar hiding instead of floating over app content.
            if NSMenu.menuBarVisible() { bubble?.orderFrontRegardless() } else { bubble?.orderOut(nil); close() }
        } else {
            bubble?.orderOut(nil); bubble = nil
            if fallback == nil {
                let item = NSStatusBar.system.statusItem(withLength: Self.width)
                item.autosaveName = "UsageBarCursor"; fallback = item; button = item.button
                button?.target = self; button?.action = #selector(toggle); button?.imagePosition = .imageOnly
                button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
            }
            fallback?.isVisible = true
            fallback?.length = Self.width
        }
        // An accessory panel otherwise follows the app's Aqua appearance, while
        // NSStatusBarButton follows the wallpaper's menu-bar appearance.
        bubble?.appearance = NSAppearance(named: .darkAqua)
        redraw()
    }

    private func redraw() {
        let usage = state.usage, error = state.error, stale = state.stale || state.error != nil
        let labelFont = NSFont.systemFont(ofSize: 8.5, weight: .semibold)
        func labelWidth(_ label: String) -> CGFloat { (label as NSString).size(withAttributes: [.font: labelFont]).width }
        // Longer labels need extra room so their left edge has the same icon
        // clearance as the widest standard label, while keeping the 4pt bar gap.
        let labelInset = max(0, max(labelWidth("Plan"), labelWidth("API")) - max(labelWidth("5h"), labelWidth("wk")))
        let image = NSImage(size: NSSize(width: Self.width, height: Panel.h), flipped: false) { _ in
            // Image-only NSButtons may ask NSImage to draw in an Aqua cache even
            // inside a dark panel. Render the menu-bar palette explicitly.
            NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance {
            Panel.glass(NSRect(x: 0, y: 0, width: Self.width, height: Panel.h))
            let ctx = NSGraphicsContext.current!
            ctx.saveGraphicsState(); defer { ctx.restoreGraphicsState() }
            if stale && usage != nil { ctx.cgContext.setAlpha(0.5) }
            Panel.drawIcon("cursor")
            let plan = usage?.percent.map { Window(percent: $0, resetsAt: usage?.resetsAt) }
            let api = usage?.apiPercent.map { Window(percent: $0, resetsAt: usage?.resetsAt) }
            Panel.row("Plan", plan, 0, Panel.h / 2 + 5.75, leadWeek,
                      value: usage?.unlimited == true && usage?.percent == nil ? "∞" : nil, reset: usage?.resetsAt, inset: labelInset)
            Panel.row("API", api, 0, Panel.h / 2 - 5.75, leadWeek, reset: usage?.resetsAt, inset: labelInset)
            }
            return true
        }
        image.isTemplate = false; button?.image = image
        let value = usage?.percent.map { "\(Int($0.rounded())) percent of billing-cycle allowance used" } ?? (usage?.unlimited == true ? "Unlimited plan" : "Usage unavailable")
        button?.setAccessibilityLabel("Cursor: \(value). \(error ?? "Open usage details")")
        button?.toolTip = "Cursor · \(value)\(stale && usage != nil ? " · Last known usage" : "")"
        if let detail {
            var frame = detail.frame
            let top = frame.maxY
            frame.size.height = Self.detailHeight(state)
            frame.origin.y = top - frame.height
            detail.setFrame(frame, display: true)
        }
    }

    @objc func toggle() {
        if detail?.isVisible == true { close(); return }
        willOpen?()
        guard let anchor = button?.window else { return }
        let height = Self.detailHeight(state)
        let panel = SessionWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: height),
                                  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.appearance = NSAppearance(named: .darkAqua); panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.contentView = NSHostingView(rootView: CursorDetails(state: state,
            refresh: { [weak self] in self?.refresh() }, connect: { [weak self] in self?.refresh(allowPrompt: true) }))
        panel.setFrameOrigin(NSPoint(x: anchor.frame.midX - Self.width / 2, y: anchor.frame.minY - height - 8))
        detail = panel; panel.orderFrontRegardless(); panel.makeKey()
        outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.close() }
        local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            if event.type == .keyDown && event.keyCode == 53 { self?.close(); return nil }
            if event.type != .keyDown, event.window !== self?.detail, event.window !== self?.button?.window { self?.close() }
            return event
        }
    }

    func close() {
        detail?.orderOut(nil); detail = nil
        if let outside { NSEvent.removeMonitor(outside); self.outside = nil }
        if let local { NSEvent.removeMonitor(local); self.local = nil }
    }
}

private struct CursorDetails: View {
    @ObservedObject var state: CursorState
    let refresh: () -> Void
    let connect: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                if let icon = NSImage(named: "cursor") { Image(nsImage: icon).resizable().frame(width: 18, height: 18).accessibilityHidden(true) }
                Text("Cursor").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
                Button(action: refresh) { Image(systemName: "arrow.clockwise") }.buttonStyle(.plain).disabled(state.loading).accessibilityLabel("Refresh Cursor usage")
            }
            if let usage = state.usage {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(usage.percent.map { "\(Int($0.rounded()))%" } ?? (usage.unlimited ? "Unlimited" : "—")).font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
                    if usage.percent != nil { Text("used").font(.system(size: 11)).foregroundStyle(.secondary) }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(usage.plan) · billing cycle").font(.system(size: 11, weight: .medium))
                    if let reset = usage.resetsAt { Text("Resets \(reset, format: .dateTime.month(.abbreviated).day()) · \(countdown(reset)) left").font(.system(size: 10)).foregroundStyle(.secondary) }
                }
                if let percent = usage.percent, let target = usage.target(at: Date()) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack { Text("Cycle target"); Spacer(minLength: 0); Text("\(Int(target.rounded()))%") }.font(.system(size: 10, weight: .medium)).monospacedDigit()
                        GeometryReader { geometry in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.white.opacity(0.18))
                                Capsule().fill(Color(nsColor: Style.color(percent))).frame(width: geometry.size.width * percent / 100)
                                RoundedRectangle(cornerRadius: 1).fill(.white).frame(width: 2, height: 9).offset(x: max(0, min(geometry.size.width - 2, geometry.size.width * target / 100)))
                            }
                        }.frame(height: 5)
                        Text("100% by reset").font(.system(size: 10)).foregroundStyle(.secondary)
                    }.accessibilityElement(children: .ignore).accessibilityLabel("Billing cycle pacing: \(Int(percent)) percent used, target now \(Int(target)) percent")
                }
            }
            if let error = state.error {
                Text(error).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                if state.usage == nil { Button("Connect Cursor", action: connect).font(.system(size: 11, weight: .medium)).disabled(state.loading) }
            } else if state.loading && state.usage == nil {
                Text("Reading Cursor usage…").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            HStack {
                Text(state.loading ? "Updating…" : state.usage == nil ? "Not connected" : state.error != nil || state.stale ? "Last known usage" : "Updated \(state.updated.map { $0.formatted(date: .omitted, time: .shortened) } ?? "—")")
                    .font(.system(size: 9)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Link(destination: URL(string: "https://cursor.com/dashboard/usage")!) { Image(systemName: "arrow.up.right") }.accessibilityLabel("Open Cursor usage dashboard")
            }
        }
        .padding(12).frame(width: CursorBar.width, height: CursorBar.detailHeight(state), alignment: .topLeading)
        .modifier(SessionGlass()).environment(\.colorScheme, .dark)
    }
}
