import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Gestaltung „Werkstatt bei Nacht“: Graphit-Flächen, ein warmes Filament-Orange als Akzent.
enum Theme {
    static let accent = Color(hex: 0xFF7A1A)
    static let accentDeep = Color(hex: 0xE0560B)
    static let canvas = Color(hex: 0x0C0E12)
    static let panel = Color(hex: 0x14171D)
    static let card = Color(hex: 0x1B1F27)
    static let cardRaised = Color(hex: 0x232833)
    static let hairline = Color.white.opacity(0.07)
    static let textSecondary = Color.white.opacity(0.58)
    static let textTertiary = Color.white.opacity(0.36)
    static let success = Color(hex: 0x37D399)
    static let warning = Color(hex: 0xFFC145)
    static let danger = Color(hex: 0xFF5D62)
    static let info = Color(hex: 0x5AB4FF)

    static let accentGradient = LinearGradient(colors: [Color(hex: 0xFF9A3D), Color(hex: 0xF05A0F)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing)
    static let radius: CGFloat = 20
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }

    /// „#RRGGBB“ oder „#RRGGBBAA“
    init?(hexString: String) {
        var s = hexString.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count >= 6, let v = UInt32(s.prefix(6), radix: 16) else { return nil }
        self.init(hex: v)
    }

    /// „#RRGGBB“ (sRGB)
    var hexString: String {
        #if canImport(UIKit)
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        #else
        let ns = NSColor(self).usingColorSpace(.sRGB) ?? .black
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ns.getRed(&r, green: &g, blue: &b, alpha: &a)
        #endif
        func c(_ x: CGFloat) -> Int { max(0, min(255, Int((x * 255).rounded()))) }
        return String(format: "#%02X%02X%02X", c(r), c(g), c(b))
    }
}

// MARK: - Karten

/// Abgesetzte Fläche für eine Gruppe von Einstellungen
struct Card<Content: View>: View {
    var title: String?
    var symbol: String?
    var trailing: AnyView?
    var content: Content

    init(_ title: String? = nil, symbol: String? = nil, trailing: AnyView? = nil,
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.trailing = trailing
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                HStack(spacing: 8) {
                    if let symbol {
                        Image(systemName: symbol)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                            .frame(width: 18)
                    }
                    Text(title)
                        .font(.system(.headline, design: .rounded))
                    Spacer(minLength: 0)
                    if let trailing { trailing }
                }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(Theme.hairline))
    }
}

/// Aufklappbarer Bereich für Details
struct Disclosure<Content: View>: View {
    let title: String
    let symbol: String
    var summary: String?
    /// erst beim Aufklappen erzeugt
    let content: () -> Content
    @State private var open: Bool

    init(_ title: String, symbol: String, summary: String? = nil, initiallyOpen: Bool = false,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.symbol = symbol
        self.summary = summary
        self.content = content
        _open = State(initialValue: initiallyOpen)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.25)) { open.toggle() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: symbol)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 22)
                    Text(title).font(.subheadline.weight(.semibold))
                    Spacer()
                    if let summary, !open {
                        Text(summary).font(.caption).foregroundStyle(Theme.textTertiary).lineLimit(1)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Theme.textTertiary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .padding(14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                VStack(alignment: .leading, spacing: 12) { content() }
                    .padding([.horizontal, .bottom], 14)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(Theme.hairline))
    }
}

// MARK: - Bausteine

/// Feine Trennlinie in Karten
struct RowDivider: View {
    var body: some View { Rectangle().fill(Theme.hairline).frame(height: 1) }
}

/// Kennzahl mit Symbol
struct StatTile: View {
    let value: String
    let label: String
    let symbol: String
    var tint: Color = Theme.accent

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol)
                .font(.callout.weight(.semibold))
                .foregroundStyle(tint)
                .frame(height: 20)
            Text(value)
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.cardRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Kleine Plakette (z. B. Filamenttyp)
struct Tag: View {
    let text: String
    var tint: Color = Theme.accent

    var body: some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .foregroundStyle(tint)
            .background(tint.opacity(0.14), in: Capsule())
    }
}

/// Farbfeld eines Filaments
struct FilamentSwatch: View {
    let hex: String
    var size: CGFloat = 18

    var body: some View {
        Circle()
            .fill(Color(hexString: hex) ?? .gray)
            .frame(width: size, height: size)
            .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1))
            .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
    }
}

/// Hauptknopf mit Verlauf
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 40)
            .background(enabled ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Color.white.opacity(0.1)),
                        in: Capsule())
            .shadow(color: enabled ? Theme.accent.opacity(0.35) : .clear, radius: 10, y: 4)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(enabled ? 1 : 0.5)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

/// Zurückhaltender Knopf auf dunklem Grund
struct SecondaryButtonStyle: ButtonStyle {
    var tint: Color = .white
    @Environment(\.isEnabled) var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(minHeight: 38)
            .background(Color.white.opacity(configuration.isPressed ? 0.14 : 0.08), in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.hairline))
            .opacity(enabled ? 1 : 0.4)
    }
}

/// Runder Werkzeugknopf (Werkzeugleiste über der 3D-Ansicht)
struct ToolButtonStyle: ButtonStyle {
    var active = false
    @Environment(\.isEnabled) var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .medium))
            .labelStyle(.iconOnly)
            .frame(width: 44, height: 44)
            .foregroundStyle(active ? .white : (enabled ? Color.white.opacity(0.9) : Color.white.opacity(0.3)))
            .background {
                if active {
                    Circle().fill(Theme.accentGradient)
                } else {
                    Circle().fill(Color.white.opacity(configuration.isPressed ? 0.16 : 0.0))
                }
            }
            .contentShape(Circle())
    }
}

/// Leerer Zustand mit Symbol
struct EmptyState: View {
    let symbol: String
    let title: String
    let text: String

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle().fill(Theme.accent.opacity(0.12)).frame(width: 76, height: 76)
                Image(systemName: symbol)
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(Theme.accent)
            }
            Text(title).font(.headline)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(28)
        .frame(maxWidth: .infinity)
    }
}

/// Hinweiszeile in einer Karte
struct Notice: View {
    let text: String
    var symbol = "exclamationmark.triangle.fill"
    var tint = Theme.warning

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text).font(.footnote).foregroundStyle(.white.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// Glasfläche für schwebende Bedienelemente über der 3D-Ansicht
struct GlassBackground: ViewModifier {
    var radius: CGFloat = 22

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        } else {
            classic(content)
        }
    }

    private func classic(_ content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .background(Theme.panel.opacity(0.55), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.white.opacity(0.1)))
            .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
    }
}

extension View {
    func glass(radius: CGFloat = 22) -> some View { modifier(GlassBackground(radius: radius)) }
}

extension View {
    /// Großes Blatt auf dem iPad (ab iPadOS 18)
    @ViewBuilder
    func largeSheet() -> some View {
        if #available(iOS 18.0, *) {
            self.presentationSizing(.page)
        } else {
            self
        }
    }
}
