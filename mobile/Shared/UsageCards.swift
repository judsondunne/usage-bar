import SwiftUI

struct PlatformCard: View {
    let platform: PlatformUsage
    var now = Date()
    var compact = false
    private var tint: Color { platform.id == "claude" ? .orange : .mint }
    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 12) {
            HStack(spacing: 5) {
                Image(systemName: platform.id == "claude" ? "sparkle" : "terminal")
                    .foregroundStyle(tint).accessibilityHidden(true)
                Text(platform.name).font(compact ? .caption.weight(.semibold) : .subheadline.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 0)
            }
            if platform.windows.isEmpty {
                Text("Not connected").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(platform.windows) { window in
                VStack(spacing: compact ? 3 : 4) {
                    HStack {
                        Text(window.label).foregroundStyle(.secondary)
                        Spacer(minLength: 2)
                        Text("\(Int(window.usedPercent.rounded()))%")
                            .foregroundStyle(tint).fontWeight(.semibold).monospacedDigit()
                    }.font(compact ? .caption2 : .caption)
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.14))
                            Capsule().fill(tint.gradient).frame(width: geometry.size.width * min(1, max(0, window.usedPercent / 100)))
                        }
                    }.frame(height: 5)
                    HStack(spacing: 3) {
                        Text(window.resetsAt > now ? "Resets" : "Reset due")
                        Spacer(minLength: 0)
                        if window.resetsAt > now {
                            Text(window.resetsAt, style: .timer).monospacedDigit().multilineTextAlignment(.trailing)
                        } else { Text("Refresh").fontWeight(.medium) }
                    }.font(.caption2).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(window.label) usage \(Int(window.usedPercent.rounded())) percent. Reset \(window.resetsAt.formatted()).")
            }
            if !compact {
                if platform.isFresh(at: now) {
                    Text("Checked \(platform.updatedAt!, style: .relative) ago").font(.caption2).foregroundStyle(.secondary)
                } else {
                    Label("Last known usage", systemImage: "clock").font(.caption2).foregroundStyle(.orange)
                }
            }
        }
        .padding(compact ? 8 : 16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: compact ? 16 : 22))
        .overlay(RoundedRectangle(cornerRadius: compact ? 16 : 22).strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
    }
}

struct UsagePair: View {
    let snapshot: UsageSnapshot
    var compact = false
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(snapshot.providers) { platform in
                PlatformCard(platform: platform, compact: compact)
            }
        }
    }
}
