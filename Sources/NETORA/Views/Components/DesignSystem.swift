import SwiftUI
import AppKit
import NetoraCore

/// NETORA's monochrome design language: primary (black/white) for download & emphasis,
/// a mid-gray for upload & secondary data, hairline separators, rounded material cards.
enum Theme {
    static let download = Color.primary
    static let upload = Color.secondary.opacity(0.55)
    static let cardRadius: CGFloat = 14
    static let hairline = Color.primary.opacity(0.08)
    static let warning = Color.orange
    static let critical = Color.red

    static func levelColor(_ level: PlanStatus.Level) -> Color {
        switch level {
        case .normal: return .primary
        case .warning: return warning
        case .critical, .exhausted: return critical
        }
    }
}

struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .underWindowBackground
    var blending: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blending
        v.state = .followsWindowActiveState
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = material
        v.blendingMode = blending
    }
}

struct Card<Content: View>: View {
    var title: String?
    var symbol: String?
    var trailing: AnyView?
    @ViewBuilder var content: Content

    init(_ title: String? = nil, symbol: String? = nil, trailing: AnyView? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.trailing = trailing
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if title != nil || trailing != nil {
                HStack(spacing: 6) {
                    if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary) }
                    if let title {
                        Text(title.uppercased())
                            .font(.system(size: 10.5, weight: .semibold))
                            .tracking(0.6)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    trailing
                }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.hairline))
    }
}

/// Large figure with caption, e.g. "4.82 GB — Today".
struct StatValue: View {
    var value: String
    var caption: String
    var detail: String? = nil
    var size: CGFloat = 26

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(.system(size: size, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(caption).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            if let detail { Text(detail).font(.system(size: 10.5)).foregroundStyle(.tertiary) }
        }
    }
}

struct RateLabel: View {
    var symbol: String
    var value: String
    var caption: String
    var color: Color

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(color)
                .frame(width: 22, height: 22)
                .background(Color.primary.opacity(0.06), in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(value).font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit()
                    .contentTransition(.numericText())
                Text(caption).font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
    }
}

struct UsageBar: View {
    var fraction: Double
    var color: Color = .primary
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule().fill(color).frame(width: max(height, geo.size.width * min(max(fraction, 0), 1)))
                    .opacity(fraction > 0 ? 1 : 0)
            }
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.35), value: fraction)
        .accessibilityValue(Text("\(Int(fraction * 100)) percent"))
    }
}

struct ProgressRing: View {
    var fraction: Double
    var color: Color = .primary
    var lineWidth: CGFloat = 9
    var label: String
    var caption: String

    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.08), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: min(max(fraction, 0), 1))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.5), value: fraction)
            VStack(spacing: 1) {
                Text(label).font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(caption).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct AppIconView: View {
    var app: AppIdentity
    var size: CGFloat = 22

    var body: some View {
        Image(nsImage: AppIconCache.icon(for: app))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .foregroundStyle(.secondary)
    }
}

struct Pill: View {
    var text: String
    var symbol: String? = nil
    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol) }
            Text(text)
        }
        .font(.system(size: 10, weight: .semibold))
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Color.primary.opacity(0.07), in: Capsule())
        .foregroundStyle(.secondary)
    }
}

struct EmptyStateView: View {
    var symbol: String
    var title: String
    var message: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 26, weight: .light)).foregroundStyle(.tertiary)
            Text(title).font(.system(size: 13, weight: .semibold))
            Text(message).font(.system(size: 11.5)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }
}

struct NoticeBanner: View {
    var symbol: String = "info.circle"
    var text: String
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary)
            Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct PageHeader: View {
    var title: String
    var subtitle: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 24, weight: .bold))
            if let subtitle { Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension DateFormatter {
    static func netora(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate(format)
        return f
    }
}

enum Fmt {
    static let day = DateFormatter.netora("EEE d MMM")
    static let shortDay = DateFormatter.netora("EEE")
    static let date = DateFormatter.netora("d MMM yyyy")
    static let dateTime = DateFormatter.netora("d MMM yyyy HH:mm")
    static let month = DateFormatter.netora("MMMM yyyy")
    static let time = DateFormatter.netora("HH:mm:ss")

    static func range(_ i: DateInterval) -> String {
        "\(date.string(from: i.start)) – \(date.string(from: i.end.addingTimeInterval(-1)))"
    }

    static func percent(_ v: Double, digits: Int = 0) -> String {
        String(format: "%.\(digits)f%%", v * 100)
    }

    static func signedPercent(_ v: Double) -> String {
        String(format: "%@%.1f%%", v >= 0 ? "+" : "−", abs(v) * 100)
    }
}
