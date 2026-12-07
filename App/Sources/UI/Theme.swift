import SwiftUI
import UIKit
import VAGKit

/// Graphite + electric cyan. All text colors keep ≥ 4.5:1 contrast on `surface`.
enum Theme {
    static let background = Color(red: 0.043, green: 0.051, blue: 0.067)
    static let surface = Color(red: 0.082, green: 0.094, blue: 0.118)
    static let surfaceRaised = Color(red: 0.122, green: 0.137, blue: 0.169)
    static let stroke = Color.white.opacity(0.08)
    static let accent = Color(red: 0.18, green: 0.84, blue: 0.93)
    static let accentSoft = Color(red: 0.18, green: 0.84, blue: 0.93).opacity(0.16)
    static let ok = Color(red: 0.30, green: 0.86, blue: 0.56)
    static let warning = Color(red: 1.0, green: 0.73, blue: 0.27)
    static let danger = Color(red: 1.0, green: 0.40, blue: 0.43)
    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.68)
    static let textTertiary = Color.white.opacity(0.56)

    static let radius: CGFloat = 16

    static func mono(_ style: Font.TextStyle = .body, weight: Font.Weight = .regular) -> Font {
        .system(style, design: .monospaced).weight(weight)
    }

    static func color(for status: ControlUnitInfo.Status) -> Color {
        switch status {
        case .ok: return ok
        case .faults: return warning
        case .unreachable, .notScanned: return textTertiary
        case .error: return danger
        }
    }

    static func voltageColor(_ v: Double) -> Color {
        if v >= 12.4 { return ok }
        if v >= 11.8 { return warning }
        return danger
    }

    static func configureAppearance() {
        let nav = UINavigationBarAppearance()
        nav.configureWithOpaqueBackground()
        nav.backgroundColor = UIColor(background)
        nav.shadowColor = .clear
        nav.titleTextAttributes = [.foregroundColor: UIColor.white]
        nav.largeTitleTextAttributes = [.foregroundColor: UIColor.white]
        UINavigationBar.appearance().standardAppearance = nav
        UINavigationBar.appearance().scrollEdgeAppearance = nav
        UINavigationBar.appearance().compactAppearance = nav

        let tab = UITabBarAppearance()
        tab.configureWithOpaqueBackground()
        tab.backgroundColor = UIColor(surface)
        tab.shadowColor = UIColor(white: 1, alpha: 0.06)
        UITabBar.appearance().standardAppearance = tab
        UITabBar.appearance().scrollEdgeAppearance = tab
        UITableView.appearance().backgroundColor = .clear
    }
}

enum Haptics {
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func warning() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
    static func error() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
}

// MARK: - Containers

struct Card<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).stroke(Theme.stroke))
    }
}

struct SectionTitle: View {
    let title: String
    var trailing: String?

    init(_ title: String, trailing: String? = nil) {
        self.title = title
        self.trailing = trailing
    }

    var body: some View {
        HStack {
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .tracking(0.8)
                .foregroundColor(Theme.textSecondary)
            Spacer()
            if let trailing {
                Text(trailing).font(.caption).foregroundColor(Theme.textTertiary)
            }
        }
        .accessibilityAddTraits(.isHeader)
    }
}

/// Screen background used by every scroll view.
struct ScreenBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
    }
}

extension View {
    func screenBackground() -> some View { modifier(ScreenBackground()) }

    /// Plain list row look on the dark background.
    func darkRow() -> some View {
        listRowBackground(Theme.surface)
    }
}

// MARK: - Buttons

struct PrimaryButtonStyle: ButtonStyle {
    var color: Color = Theme.accent
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundColor(.black)
            .frame(maxWidth: .infinity, minHeight: 50)
            .padding(.horizontal, 16)
            .background(color.opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.35),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    var color: Color = Theme.accent
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundColor(isEnabled ? color : Theme.textTertiary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.horizontal, 12)
            .background(color.opacity(configuration.isPressed ? 0.24 : 0.13),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Small pieces

struct Pill: View {
    let text: String
    var color: Color = Theme.accent
    var icon: String?

    var body: some View {
        HStack(spacing: 4) {
            if let icon { Image(systemName: icon).font(.caption2.weight(.bold)) }
            Text(text).font(.caption.weight(.semibold)).lineLimit(1)
        }
        .foregroundColor(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.15), in: Capsule())
    }
}

struct AddressBadge: View {
    let text: String
    var color: Color = Theme.accent

    var body: some View {
        Text(text)
            .font(Theme.mono(.subheadline, weight: .bold))
            .foregroundColor(color)
            .frame(minWidth: 44, minHeight: 44)
            .padding(.horizontal, text.count > 2 ? 4 : 0)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityLabel("Address \(text)")
    }
}

struct KeyValueRow: View {
    let title: String
    let value: String
    var monospaced = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).foregroundColor(Theme.textSecondary)
            Spacer(minLength: 8)
            Text(value)
                .font(monospaced ? Theme.mono(.subheadline) : .subheadline)
                .foregroundColor(Theme.textPrimary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.subheadline)
        .contextMenu {
            Button {
                UIPasteboard.general.string = value
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct EmptyState: View {
    let icon: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 40, weight: .light))
                .foregroundColor(Theme.accent)
                .accessibilityHidden(true)
            Text(title).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
            Text(message)
                .font(.subheadline)
                .foregroundColor(Theme.textSecondary)
                .multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(PrimaryButtonStyle())
                    .padding(.top, 4)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }
}

/// A small inline status message (info / warning / error).
struct Callout: View {
    enum Kind { case info, warning, error, success }
    let kind: Kind
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundColor(color).accessibilityHidden(true)
            Text(text).font(.footnote).foregroundColor(Theme.textPrimary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var icon: String {
        switch kind {
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        case .success: return "checkmark.circle.fill"
        }
    }

    private var color: Color {
        switch kind {
        case .info: return Theme.accent
        case .warning: return Theme.warning
        case .error: return Theme.danger
        case .success: return Theme.ok
        }
    }
}

/// Monospaced hex text that wraps on byte boundaries.
struct HexText: View {
    let bytes: [UInt8]
    var highlight: Set<Int> = []
    var font: Font = Theme.mono(.footnote)

    var body: some View {
        let text = bytes.enumerated().reduce(Text("")) { partial, item in
            let (index, byte) = item
            let piece = Text(byte.hex(2) + (index == bytes.count - 1 ? "" : " "))
                .foregroundColor(highlight.contains(index) ? Theme.accent : Theme.textPrimary)
            return partial + (highlight.contains(index) ? piece.bold() : piece)
        }
        text.font(font).textSelection(.enabled)
    }
}

struct ProgressRow: View {
    let text: String
    var body: some View {
        HStack(spacing: 10) {
            ProgressView().tint(Theme.accent)
            Text(text).font(.subheadline).foregroundColor(Theme.textSecondary)
        }
    }
}
