import SwiftUI
import WidgetKit
import UserNotifications

@MainActor
final class MobileUsage: ObservableObject {
    @Published var snapshot = UsageStore.cached()
    @Published var error: String?
    @Published var loading = false
    @Published var connected = (try? UsageStore.connection()) != nil
    @Published var preview = ProcessInfo.processInfo.arguments.contains("--preview")
    func refresh() async {
        if preview { snapshot = .preview; return }
        guard connected, !loading else { return }
        loading = true; defer { loading = false }
        do {
            snapshot = try await UsageStore.refresh(); error = nil
            WidgetCenter.shared.reloadAllTimelines()
            await retryPushRegistration()
        } catch { self.error = error.localizedDescription }
    }
    func connect(endpoint: String, token: String) async -> Bool {
        do {try UsageStore.save(BridgeConnection(endpoint: endpoint, token: token)); connected = true; preview = false; await refresh(); return error == nil }
        catch {self.error = error.localizedDescription; return false}
    }
    func enableAlerts() async {
        do {
            let allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert,.sound,.badge])
            if allowed { UIApplication.shared.registerForRemoteNotifications() }
            else { error = "Allow notifications for Usage Bar in iPhone Settings to receive reset alerts." }
        } catch {self.error = error.localizedDescription}
    }
    func retryPushRegistration() async {
        guard connected else { return }
        let defaults = UserDefaults(suiteName: UsageStore.group)
        for kind in ["alerts", "widgets"] {
            if let token = defaults?.data(forKey: "push." + kind) {
                do {try await UsageStore.register(token: token, kind: kind)}
                catch {self.error = "Usage updated, but push registration needs another try."}
            }
        }
    }
    func disconnect() async -> Bool {
        do {
            try await UsageStore.revokePushRegistrations()
            UsageStore.disconnect(); snapshot = .empty; connected = false
            UIApplication.shared.unregisterForRemoteNotifications()
            WidgetCenter.shared.reloadAllTimelines()
            return true
        } catch { self.error = "Couldn't disconnect push delivery. Check your connection and try again."; return false }
    }
}

final class NotificationDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey:Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self; return true
    }
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        UserDefaults(suiteName: UsageStore.group)?.set(deviceToken, forKey: "push.alerts")
        Task {try? await UsageStore.register(token: deviceToken, kind: "alerts")}
    }
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Never log credentials, push tokens, or the full transport error.
        UserDefaults(suiteName: UsageStore.group)?.set(true, forKey: "push.registrationFailed")
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner,.sound] }
}

@main
struct UsageBarMobileApp: App {
    @UIApplicationDelegateAdaptor(NotificationDelegate.self) var notifications
    @StateObject private var model = MobileUsage()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            MobileHome(model: model)
                .preferredColorScheme(.dark)
                .task { await model.refresh() }
                .onChange(of: phase) { _, state in if state == .active {Task {await model.refresh()}} }
        }
    }
}

private struct MobileHome: View {
    @ObservedObject var model: MobileUsage
    @State private var settings = false
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if model.preview {
                        Label("Design preview · sample data", systemImage: "eye")
                            .font(.caption.weight(.medium)).foregroundStyle(.orange)
                    }
                    if model.snapshot.providers.isEmpty {
                        ContentUnavailableView("Your plans, at a glance", systemImage: "chart.bar.xaxis",
                            description: Text("Connect a small always-on usage bridge to keep your Home Screen widget and reset alerts working while your Mac is off."))
                        Button("Connect usage bridge") {settings = true}.buttonStyle(.borderedProminent).frame(maxWidth: .infinity)
                    } else {
                        UsagePair(snapshot: model.snapshot)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Use it before it resets.").font(.title2.weight(.semibold))
                            Text("Get a nudge when allowance remains: one hour before a 5-hour reset, or one day before a weekly reset.")
                                .font(.subheadline).foregroundStyle(.secondary)
                            Button("Enable reset alerts") {Task {await model.enableAlerts()}}
                                .buttonStyle(.borderedProminent).padding(.top, 4).disabled(model.preview || !model.connected)
                            if model.snapshot.pushConfigured == false {
                                Label("Push delivery isn't configured on the bridge yet.",systemImage:"exclamationmark.circle")
                                    .font(.caption).foregroundStyle(.orange)
                            }
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Add your widget").font(.headline)
                            Text("Touch and hold the Home Screen, tap Edit → Add Widget, then search Usage Bar. Choose both plans or either platform.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    if let error = model.error {
                        Label(error,systemImage:"exclamationmark.circle").font(.callout).foregroundStyle(.orange)
                    }
                    Text("iOS chooses widget refresh timing. Reset countdowns stay live; usage shows when it was last checked. Alerts are sent only after a fresh usage check.")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(20)
            }
            .background(Color.black.gradient)
            .navigationTitle("Usage Bar")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings",systemImage:"gearshape") {settings=true}
                }
            }
            .refreshable {await model.refresh()}
            .sheet(isPresented:$settings) {ConnectionSettings(model:model)}
        }
    }
}

private struct ConnectionSettings: View {
    @ObservedObject var model: MobileUsage
    @Environment(\.dismiss) private var dismiss
    @State private var endpoint = (try? UsageStore.connection().endpoint.absoluteString) ?? ""
    @State private var token = ""
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("HTTPS address",text:$endpoint).textContentType(.URL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Connection key",text:$token).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button(model.loading ? "Connecting…" : "Connect") {
                        Task {if await model.connect(endpoint:endpoint,token:token) {token="";dismiss()}}
                    }.disabled(model.loading || token.isEmpty)
                } header: { Text("Private usage bridge") } footer: {
                    Text("The key is stored in your iPhone Keychain. This app receives usage percentages and reset times, never Claude or Codex account credentials.")
                }
                if let error=model.error {Section {Text(error).foregroundStyle(.orange)}}
                if model.connected {
                    Section {
                        Button("Disconnect this iPhone",role:.destructive) {Task {if await model.disconnect() {dismiss()}}}
                    } footer: { Text("Disconnect removes this iPhone’s push registrations and its locally saved connection.") }
                }
            }.navigationTitle("Connection").navigationBarTitleDisplayMode(.inline)
                .toolbar {ToolbarItem(placement:.cancellationAction) {Button("Done") {dismiss()}}}
        }
    }
}
