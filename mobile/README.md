# Usage Bar on iPhone

A small native iOS app and WidgetKit extension, styled like the Mac's frosted-black usage bubbles. It contains no JavaScript runtime, web view, analytics, advertising SDK, or third-party Swift dependency. The native release build is approximately 1.4 MB before installation overhead.

## What is and is not possible

- A Home Screen widget requires an installed containing app. After setup, the containing app can be removed from the Home Screen while leaving it in App Library; do not uninstall it.
- iOS controls widget refreshes. This implementation requests an update every 15 minutes, provides a manual refresh button, and accepts WidgetKit push updates on iOS 26+. Neither timeline requests nor widget push updates guarantee instantaneous usage changes. Apple describes typical frequently viewed widgets as receiving 40–70 refreshes a day, usually 15–60 minutes apart.
- Reset countdowns can tick live without network requests. Percentages always retain their observation time; cached usage is never described as live.
- Fresh, conditional reset alerts while the Mac is off require an independent collector. A phone-only scheduled local reminder cannot recheck an account at delivery time if iOS does not give it background execution.
- PWAs can support iOS web notifications, but cannot install a native WidgetKit Home Screen widget. A Shortcut or Scriptable-based option adds its own host app and the same refresh constraints.

Sources: [Widget refresh limits](https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date), [Widget push updates](https://developer.apple.com/documentation/widgetkit/updating-widgets-with-widgetkit-push-notifications), [Widget extensions](https://developer.apple.com/documentation/widgetkit/creating-a-widget-extension), [local notifications](https://developer.apple.com/documentation/usernotifications/scheduling-a-notification-locally-from-your-app).

## Smallest implemented architecture

One private bridge process runs the official, unmodified Claude Code and Codex CLIs to read the subscription's usage limits. It exposes a small HTTPS JSON snapshot to the phone and submits notifications directly to Apple APNs. There is no separate database, dashboard, queue, Firebase dependency, or second backend service. A private persistent volume holds the official CLIs' separate sign-ins and a small JSON snapshot/notification ledger.

The bridge polls every 2 minutes. It sends a reminder once per device/platform/window/reset when *some* allowance remains and reset is within 1 hour for a 5-hour window or 24 hours for a weekly window. It sends only from a successful check less than 5 minutes old. A full allowance, failed check, missing reset, or past reset suppresses the reminder. The pre-send ledger prevents blind replays after a crash or ambiguous network outcome. “Accepted” means APNs accepted delivery, not that a person saw the alert; Focus, network, notification settings, and Apple's scheduling still apply.

Widget push refreshes are limited to at most one attempt per 15 minutes when usage changes. The native widget also has its own timeline and refresh button. Widget push and notification alert tokens are independent.

Claude-only, Codex-only, and combined configurations are supported. The iPhone receives percentages/reset times and a private bridge read key, **not provider login credentials**. Connection configuration is in the shared iOS Keychain; the shared snapshot has first-unlock file protection. An unconfigured installation shows connection instructions and does not display mock values. Gallery previews use explicitly separate sample data.

### Hosting and cost

`bridge/fly.toml` defines one 512 MB shared-CPU Fly Machine, one small volume, HTTPS, and no automatic stop. The official pricing checked December 13, 2026 was $3.69/month for the Machine in `ewr`, plus $0.15/month for a 1 GB volume and small egress charges. Existing account allowances can reduce the bill; they are not assumed. No hosting resource, cloud credential, or billable machine is created by building this project. [Fly pricing](https://fly.io/docs/about/pricing/).

The CLIs' account/rate-limit interfaces are not a stable public usage API. A provider update can require adapter changes. No API billing estimate is substituted for subscription usage. Sign in separately using each provider's own flow on the bridge. Do not copy a Mac's existing refresh-token files to another machine. [Claude credential and hosting guidance](https://code.claude.com/docs/en/legal-and-compliance).

## Build and test

Requires Xcode with iOS 26 SDK, XcodeGen, and Node 22+ for the bridge tests. No npm dependencies are needed to run the bridge's code or its tests. The Docker image installs only the two official provider CLIs, pinned to the versions in `bridge/Dockerfile`.

```sh
xcodegen generate --spec mobile/project.yml
xcodebuild -project mobile/UsageBarMobile.xcodeproj -scheme UsageBarMobile \
  -destination 'platform=iOS Simulator,name=YOUR_SIMULATOR' CODE_SIGNING_ALLOWED=NO test
node --test mobile/bridge/test.mjs
```

To build for a device, select the appropriate signing team in Xcode or supply `DEVELOPMENT_TEAM`. The app and widget require the same app group/keychain sharing capabilities plus Push Notifications. Development profiles, including release builds signed with a development profile, register against APNs sandbox. Distribution/App Store profiles use production.

The Mac source and app are independent and unchanged by this mobile addition.

## Activation (not performed by builds/tests)

1. Approve the cloud destination and its potential recurring cost. Use an isolated app in your own account. The image and code are prepared, but **no production host is provisioned or activated by default**.
2. Create the small private persistent volume; set `BRIDGE_TOKEN` to a random value of at least 32 characters via the host's encrypted secrets mechanism. Do not commit the token, put it in URLs, or reuse a provider credential. Replace the placeholder Fly app name and deploy exactly one Machine, not HA replicas.
3. Sign into each selected official CLI on the bridge using the provider's own login flow. For Codex, `codex login --device-auth` provides a headless flow. Claude uses its own `claude auth login`. Run these as the container's unprivileged `node` user (`runuser -u node -- claude auth login`, or `runuser -u node -- codex login --device-auth`). Keep these separate from desktop sessions. Set `PROVIDERS=claude`, `codex`, or `claude,codex` as appropriate.
4. Configure an Apple APNs signing key for your own developer team. Store the private `.p8` file securely on the private volume, readable only by the bridge's unprivileged user. Set `APNS_TEAM_ID`, `APNS_KEY_ID`, `APNS_KEY_PATH`, and `APNS_BUNDLE_ID=com.judsondunne.usagebar.mobile`. Do not publish the private key. Startup validates that the configured key is readable before processing notifications.
5. Install the signed app on an unlocked, paired iPhone with Developer Mode enabled, or distribute through your existing Apple workflow. Open the app, enter the bridge HTTPS origin and private connection key, then enable reset alerts. Add either the combined medium widget or a single-platform small widget from the Home Screen gallery. Widgets and alert tokens register automatically and retry after connection.
6. Verify real APNs alert acceptance and physical delivery separately from local/mock tests. Also verify a widget fetch with the Mac powered off. Neither physical delivery nor Mac-off cloud operation is claimed by the local test suite.

## Verification completed locally

- Both native targets compile for iOS Simulator; a development-signed iPhone build was produced.
- Real usage was read successfully for both providers through the existing official local CLIs without reading/exporting their credential files.
- Bridge tests exercise normalization, stale-data rejection, full-quota suppression, authentication, malformed device input, deduplication across restarts, uncertain APNs outcomes, device revocation, and CLI stream/timeout behavior.
- Native tests cover both ISO timestamp formats, data/schema validation, stale presentation, secure endpoint validation, and APNs environment selection from provisioning profiles.
- The native widget was inspected in the actual iOS WidgetKit gallery on a dedicated simulator. Gallery sample data is separate from connected production data.
- Cloud deployment, fresh cloud sign-ins, APNs private-key setup, physical push delivery and Mac-off operation remain activation checks. Device installation can require the iPhone to be unlocked.
