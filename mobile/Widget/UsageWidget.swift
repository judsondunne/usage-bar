import WidgetKit
import SwiftUI
import AppIntents

struct UsageEntry: TimelineEntry {
    let date: Date
    let snapshot: UsageSnapshot
    var configurationMissing = false
}
struct RefreshUsage: AppIntent {
    static var title: LocalizedStringResource = "Refresh usage"
    static var description = IntentDescription("Check your usage bridge now.")
    func perform() async throws -> some IntentResult {
        _ = try await UsageStore.refresh()
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}
struct UsageProvider: TimelineProvider {
    func placeholder(in context: Context) -> UsageEntry {UsageEntry(date:.now,snapshot:.preview)}
    func getSnapshot(in context: Context, completion: @escaping (UsageEntry)->Void) {
        completion(UsageEntry(date:.now,snapshot:context.isPreview ? .preview : UsageStore.cached()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<UsageEntry>)->Void) {
        Task {
            let snapshot = (try? await UsageStore.refresh()) ?? UsageStore.cached()
            if let token = UserDefaults(suiteName: UsageStore.group)?.data(forKey:"push.widgets") {
                try? await UsageStore.register(token:token,kind:"widgets")
            }
            let now=Date()
            // A stale-state entry changes the presentation even if iOS postpones the next network reload.
            let stale=now.addingTimeInterval(300)
            completion(Timeline(entries:[UsageEntry(date:now,snapshot:snapshot),UsageEntry(date:stale,snapshot:snapshot)],policy:.after(now.addingTimeInterval(900))))
        }
    }
}
struct UsageWidgetPush: WidgetPushHandler {
    func pushTokenDidChange(_ pushInfo: WidgetPushInfo, widgets: [WidgetInfo]) {
        UserDefaults(suiteName:UsageStore.group)?.set(pushInfo.token,forKey:"push.widgets")
        Task {try? await UsageStore.register(token:pushInfo.token,kind:"widgets")}
    }
}
struct WidgetFace: View {
    let entry: UsageEntry
    var platform: String?
    var body: some View {
        let providers=entry.snapshot.providers.filter {platform == nil || $0.id == platform}
        VStack(alignment:.leading,spacing:6) {
            if providers.isEmpty {
                VStack(alignment:.leading,spacing:8) {
                    Label("Usage Bar",systemImage:"chart.bar.xaxis").font(.headline)
                    Text("Open Usage Bar to connect.").font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
            } else {
                HStack(alignment:.top,spacing:6) {
                    ForEach(providers) {p in PlatformCard(platform:p,now:entry.date,compact:true)}
                }
                HStack {
                    if providers.contains(where:{!$0.isFresh(at:entry.date)}) {
                        Text("Last known · ").foregroundStyle(.orange)
                    }
                    if let checked=providers.compactMap(\.updatedAt).min() {
                        Text(checked,style:.relative).monospacedDigit()
                    }
                    Spacer(minLength:2)
                }.font(.caption2).foregroundStyle(.secondary).padding(.trailing, 20)
            }
        }
        .padding(6)
        .overlay(alignment: .bottomTrailing) {
            if !providers.isEmpty {
                Button(intent: RefreshUsage()) { Image(systemName: "arrow.clockwise").font(.caption2) }
                    .buttonStyle(WidgetRefreshStyle()).padding(6)
                    .accessibilityLabel("Refresh usage")
            }
        }
        .containerBackground(for:.widget) {Color.black.opacity(0.82)}
        .environment(\.colorScheme,.dark)
        .widgetURL(URL(string:"usagebar://open"))
    }
}
private struct WidgetRefreshStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(.secondary)
            .frame(width: 44, height: 44, alignment: .bottomTrailing)
            .contentShape(Rectangle()).opacity(configuration.isPressed ? 0.6 : 1)
    }
}
struct BothUsageWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind:"UsageBarWidget",provider:UsageProvider()) {entry in WidgetFace(entry:entry)}
            .configurationDisplayName("Claude & Codex").description("Your plans, usage, and live reset countdowns.")
            .supportedFamilies([.systemMedium]).contentMarginsDisabled().pushHandler(UsageWidgetPush.self)
    }
}
struct ClaudeUsageWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind:"UsageBarClaude",provider:UsageProvider()) {entry in WidgetFace(entry:entry,platform:"claude")}
            .configurationDisplayName("Claude usage").description("Claude usage and reset countdowns.")
            .supportedFamilies([.systemSmall]).contentMarginsDisabled().pushHandler(UsageWidgetPush.self)
    }
}
struct CodexUsageWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind:"UsageBarCodex",provider:UsageProvider()) {entry in WidgetFace(entry:entry,platform:"codex")}
            .configurationDisplayName("Codex usage").description("Codex usage and reset countdowns.")
            .supportedFamilies([.systemSmall]).contentMarginsDisabled().pushHandler(UsageWidgetPush.self)
    }
}
@main struct UsageWidgets: WidgetBundle {
    var body: some Widget {BothUsageWidget();ClaudeUsageWidget();CodexUsageWidget()}
}
