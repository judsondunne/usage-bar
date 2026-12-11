import AppKit
import ServiceManagement

import SwiftUI

struct LiveSession: Decodable, Identifiable {
    let id: String
    let provider: String
    let title: String
    let started: Double?
    let tokens: Int?
    let status: String
    let model: String
    let hostSessionId: String?

    var destination: URL? {
        if provider == "Codex", UUID(uuidString: id) != nil {
            return URL(string: "codex://threads/\(id)")
        }
        if provider == "Claude", let hostSessionId,
           hostSessionId.range(of: #"^local_[A-Za-z0-9-]{1,64}$"#, options: .regularExpression) != nil {
            var link = URLComponents()
            link.scheme = "claude"; link.host = "claude.ai"; link.path = "/epitaxy/" + hostSessionId
            return link.url
        }
        return nil
    }
}
struct SessionSnapshot: Decodable {
    let sessions: [LiveSession]
    let errors: [String: String]
}
final class SessionWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
final class SessionDashboard: ObservableObject {
    @Published var providers: [Provider] = []
    @Published var availableNames: [String] = []
    @Published var sessions: [LiveSession] = [] { didSet { onUpdate?() } }
    var onUpdate: (() -> Void)?
    @Published var errors: [String: String] = [:]
    @Published var loading = true
    @Published var updated: Date?
    private var busy = false
    func refresh() {
        guard !busy else { return }; busy = true
        DispatchQueue.global(qos: .utility).async {
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = [Bundle.main.resourceURL!.appendingPathComponent("sessions.py").path]
            process.standardOutput = output; process.standardError = FileHandle.nullDevice
            var snapshot: SessionSnapshot?
            do {
                try process.run()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                snapshot = try JSONDecoder().decode(SessionSnapshot.self, from: data)
            } catch { }
            DispatchQueue.main.async {
                self.busy = false; self.loading = false
                if let snapshot {
                    self.sessions = snapshot.sessions; self.errors = snapshot.errors; self.updated = Date()
                } else {
                    self.errors = ["Claude": "Couldn't read local sessions. Try Refresh.", "Codex": "Couldn't read local sessions. Try Refresh."]
                }
            }
        }
    }
}

private func compactTokens(_ value: Int) -> String {
    if value >= 1_000_000 { return String(format: "%.2fM", Double(value) / 1_000_000) }
    if value >= 10_000 { return String(format: "%.1fK", Double(value) / 1_000) }
    return value.formatted()
}
private func elapsed(_ start: Double?, now: Date) -> String {
    guard let start else { return "—" }
    let seconds = max(0, Int(now.timeIntervalSince1970 - start))
    if seconds >= 3600 { return "\(seconds / 3600)h \(seconds % 3600 / 60)m" }
    return "\(seconds / 60)m \(seconds % 60)s"
}

struct SessionPanelView: View {
    @ObservedObject var model: SessionDashboard
    var refresh: () -> Void
    var close: () -> Void
    var login: () -> Void
    var quit: () -> Void
    var open: (LiveSession) -> Void
    var signIn: () -> Void
    var toggleProvider: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = false
    var body: some View {
        HStack(alignment: .top, spacing: Panel.gap) {
            ForEach(model.providers, id: \.name) { provider in
                ProviderColumn(provider: provider, sessions: model.sessions.filter { $0.provider == provider.name },
                               loading: model.loading, error: model.errors[provider.name], open: open, signIn: signIn)
                    .frame(width: Panel.w)
                    .modifier(SessionGlass())
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
        .opacity(revealed ? 1 : 0)
        .scaleEffect(revealed || reduceMotion ? 1 : 0.97, anchor: .top)
        .onAppear { withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.2)) { revealed = true } }
        .contextMenu {
            ForEach(model.availableNames, id: \.self) { name in
                Toggle("Show " + name, isOn: Binding(get: { model.providers.contains { $0.name == name } }, set: { _ in toggleProvider(name) }))
                    .disabled(model.providers.count == 1 && model.providers.first?.name == name)
            }
            Divider()
            Button("Refresh", action: refresh)
            Button(SMAppService.mainApp.status == .enabled ? "Disable Open at Login" : "Enable Open at Login", action: login)
            Button("Quit Usage Bar", action: quit)
        }
    }
}

// Reuse the menu bar's own material drawing, including its sheen and rim.
private final class BubbleMaterialView: NSView {
    override var isOpaque: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        Panel.glass(bounds)
    }
}
private struct BubbleMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> BubbleMaterialView {
        let view = BubbleMaterialView()
        return view
    }
    func updateNSView(_ view: BubbleMaterialView, context: Context) { view.needsDisplay = true }
}
private struct SessionGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular.tint(.black.opacity(0.28)), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        } else {
            content.background(.ultraThinMaterial).background(.black.opacity(0.35))
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
    }
}

private struct ProviderColumn: View {
    let provider: Provider
    let sessions: [LiveSession]
    let loading: Bool
    let error: String?
    let open: (LiveSession) -> Void
    let signIn: () -> Void
    var accent: Color { provider.name == "Claude" ? Color(nsColor: Style.rgb(0xBE6747)) : Color(nsColor: Style.rgb(0x16836E)) }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                if let image = NSImage(named: provider.iconName) {
                    Image(nsImage: image).resizable().frame(width: 14, height: 14).accessibilityHidden(true)
                }
                Text(provider.name).font(.system(size: 10, weight: .semibold))
                Spacer(minLength: 2)
                Text("\(sessions.filter { $0.status == "Running" }.count) running")
                    .font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
                    .help("Running sessions")
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            Divider().padding(.horizontal, 8)
            if let usageError = provider.error {
                // Without this, a failed usage read only shows as empty bars.
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.circle.fill").font(.system(size: 9))
                        .foregroundStyle(Color(nsColor: Style.amber)).accessibilityHidden(true)
                    Text(usageError).font(.system(size: 9.5, weight: .medium))
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 2)
                    if provider.problem?.needsSignIn == true {
                        Button("Sign In…", action: signIn)
                            .font(.system(size: 9.5, weight: .semibold)).controlSize(.mini).buttonStyle(.borderedProminent)
                            .help("Opens Terminal to sign Claude Code in")
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
                Divider().padding(.horizontal, 8)
            }
            if loading {
                Text("Loading…").font(.system(size: 10)).foregroundStyle(.secondary).padding(8)
            } else if let error {
                Text("Sessions unavailable").font(.system(size: 10)).foregroundStyle(.secondary).padding(8).help(error)
            } else if sessions.isEmpty {
                Text("No running sessions").font(.system(size: 10)).foregroundStyle(.secondary).padding(8)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(sessions) { session in
                            SessionRow(session: session, accent: accent, open: { open(session) })
                            if session.id != sessions.last?.id { Divider().padding(.horizontal, 8) }
                        }
                    }
                }
                .frame(height: CGFloat(min(6, sessions.count)) * 37)
                .scrollIndicators(.hidden)
            }
            Divider().padding(.horizontal, 8)
            WeeklyPacingBar(provider: provider)
                .padding(.horizontal, 8).padding(.vertical, 9)
        }
    }
}

private struct SessionRow: View {
    let session: LiveSession
    let accent: Color
    let open: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: open) {
          VStack(alignment: .leading, spacing: 3) {
            Text(session.title.replacingOccurrences(of: "\n", with: " "))
                .font(.system(size: 10.5, weight: session.status == "Running" ? .semibold : .medium))
                .lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 3) {
                HStack(spacing: 3) {
                    Image(systemName: session.status == "Running" ? "play.fill" : "pause.fill")
                        .font(.system(size: 5, weight: .bold))
                    Text(session.status).font(.system(size: 7.5, weight: .bold))
                }
                .foregroundStyle(session.status == "Running" ? Color(nsColor: .systemGreen) : Color.secondary)
                .fixedSize()
                Spacer(minLength: 1)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(elapsed(session.started, now: context.date)).monospacedDigit()
                }
                .font(.system(size: 7, weight: .regular)).foregroundStyle(.secondary).fixedSize()
                Text("·").font(.system(size: 7)).foregroundStyle(.secondary)
                Text(session.tokens.map { compactTokens($0) + " tok" } ?? "—")
                    .font(.system(size: 7, weight: .regular)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 36)
        .contentShape(Rectangle())
        .background(hovered ? Color.white.opacity(0.10) : Color.clear)
        }
        .buttonStyle(.plain)
        .disabled(session.destination == nil)
        .onHover { hovered = $0 }
        .accessibilityLabel("Open \(session.title) in \(session.provider), \(session.status)")
        .help("\(session.title)\n\(session.status) · \(session.tokens?.formatted() ?? "Unreported") session tokens including cache")
        .accessibilityElement(children: .combine)
    }
}


private struct WeeklyPacingBar: View {
    let provider: Provider
    private var tint: Color {
        provider.name == "Claude" ? Color(red: 1, green: 0.65, blue: 0.45) : Color(red: 0.32, green: 0.88, blue: 0.75)
    }
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let pace = provider.week.flatMap { WeeklyPace(used: $0.percent, resetsAt: $0.resetsAt, now: context.date) }
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Weekly pace").fontWeight(.medium)
                    Spacer(minLength: 2)
                    Text(provider.week.map { "\(Int($0.percent.rounded()))% used" } ?? "—")
                        .monospacedDigit().foregroundStyle(tint)
                }.font(.system(size: 9))
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.12)).frame(height: 5)
                        if let usage = provider.week {
                            Capsule().fill(tint.gradient)
                                .frame(width: geometry.size.width * min(1, max(0, usage.percent / 100)), height: 5)
                        }
                        ForEach(1..<7) { day in
                            Rectangle().fill(.black.opacity(0.5)).frame(width: 1, height: 5)
                                .offset(x: geometry.size.width * CGFloat(day) / 7)
                        }
                        if let pace {
                            Capsule().fill(.white).frame(width: 2, height: 11)
                                .shadow(color: .black.opacity(0.5), radius: 1, x: 0, y: 1)
                                .offset(x: min(geometry.size.width - 2, max(0, geometry.size.width * pace.expected / 100 - 1)))
                        }
                    }.frame(height: 11)
                }.frame(height: 11)
                if let pace {
                    HStack(spacing: 2) {
                        Text("Aim \(Int(pace.expected.rounded()))% now")
                        Spacer(minLength: 1)
                        Text(provider.stale || provider.error != nil ? "Last known" : pace.status)
                    }.font(.system(size: 8)).monospacedDigit().foregroundStyle(.secondary)
                } else {
                    Text(provider.week == nil ? "Weekly usage unavailable" : "Waiting for reset update")
                        .font(.system(size: 8)).foregroundStyle(.secondary)
                }
            }
            .help(pace.map { "Goal: use \(Int($0.goal))% by the weekly reset. The white marker is your evenly spread target right now; the colored bar is actual usage. Seven segments represent seven days. Resets \(provider.week!.resetsAt!.formatted(date: .abbreviated, time: .shortened))." } ?? "Waiting for a current weekly limit and reset time.")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(provider.name) weekly usage pacing")
            .accessibilityValue(pace.map { "\(Int($0.used.rounded())) percent used. Target now \(Int($0.expected.rounded())) percent. \($0.status). Goal \(Int($0.goal)) percent by reset." } ?? "Weekly pacing unavailable")
        }
    }
}
