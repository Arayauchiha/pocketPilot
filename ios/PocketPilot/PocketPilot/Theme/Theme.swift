import SwiftUI
import UIKit

// MARK: - Palette (Paytm-inspired: deep navy + sky blue on clean white cards)

enum PP {
    /// Sky blue used for icons, fills and highlights.
    static let blue = Color(hex: 0x00BAF2)
    /// Deeper blue for tinted text and controls (readable on white).
    static let accent = Color(light: 0x0086C9, dark: 0x3CC8F5)
    /// Navy used for headings and amounts; flips to near-white in dark mode.
    static let ink = Color(light: 0x002E6E, dark: 0xE8F1FF)
    /// Always-navy fill (hero card, independent of colour scheme).
    static let navy = Color(hex: 0x002E6E)

    static let blueSoft = Color(light: 0xE3F6FD, dark: 0x0B2A3D)
    static let background = Color(light: 0xF2F5F9, dark: 0x000000)
    static let card = Color(light: 0xFFFFFF, dark: 0x1C1C1E)
    static let textSecondary = Color(light: 0x5B6B82, dark: 0x9AA6B8)
    static let hairline = Color(light: 0xE3E8EF, dark: 0x2C2C2E)

    static let success = Color(light: 0x0E9F4F, dark: 0x3DD68C)
    static let warning = Color(light: 0xE08600, dark: 0xFFB547)
    static let danger = Color(light: 0xD92D3A, dark: 0xFF6B72)

    static let heroGradient = LinearGradient(
        colors: [Color(hex: 0x002E6E), Color(hex: 0x0A4F9E)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let cornerRadius: CGFloat = 16
}

// MARK: - Colour helpers

extension Color {
    init(hex: UInt32) {
        self.init(uiColor: UIColor(hex: hex))
    }

    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light)
        })
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

// MARK: - Card

struct PPCardModifier: ViewModifier {
    var padding: CGFloat

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PP.card, in: RoundedRectangle(cornerRadius: PP.cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: PP.cornerRadius, style: .continuous)
                    .stroke(PP.hairline, lineWidth: 0.5)
            )
    }
}

extension View {
    func ppCard(padding: CGFloat = 16) -> some View {
        modifier(PPCardModifier(padding: padding))
    }
}

// MARK: - Small components

/// Round tinted tile holding an SF Symbol, like Paytm's service icons.
struct PPIconBadge: View {
    let systemName: String
    var tint: Color = PP.accent
    var size: CGFloat = 44

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: size * 0.32, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct PPChip: View {
    let text: String
    var systemImage: String?
    var tint: Color = PP.accent

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
            }
            Text(text)
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(tint.opacity(0.13), in: Capsule())
        .foregroundStyle(tint)
    }
}

struct PPSectionHeader: View {
    let title: String
    var trailing: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.headline)
                .foregroundStyle(PP.ink)
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(.footnote)
                    .foregroundStyle(PP.textSecondary)
            }
        }
        .accessibilityAddTraits(.isHeader)
    }
}

struct PPPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(
                Capsule().fill(isEnabled ? PP.accent : PP.textSecondary.opacity(0.4))
            )
            .opacity(configuration.isPressed ? 0.85 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct PPSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(PP.accent)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(Capsule().fill(PP.blueSoft))
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

/// Sticky title area used at the top of each tab (pin it with `.safeAreaInset(edge: .top)`).
struct PPScreenHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(.title, design: .rounded, weight: .heavy))
                .foregroundStyle(PP.ink)
                .accessibilityAddTraits(.isHeader)
            Text(subtitle)
                .font(.footnote)
                .foregroundStyle(PP.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .background(PP.blueSoft.ignoresSafeArea(edges: .top))
    }
}

/// Dismissible red banner for backend errors.
struct PPErrorBanner: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(PP.danger)
            Text(message)
                .font(.footnote)
                .foregroundStyle(PP.ink)
            Spacer(minLength: 0)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(PP.textSecondary)
            }
            .accessibilityLabel("Dismiss error")
        }
        .padding(14)
        .background(PP.danger.opacity(0.1), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// Light-blue wash fading into the page grey, used behind every tab.
struct PPScreenBackground: View {
    var body: some View {
        ZStack(alignment: .top) {
            PP.background
            LinearGradient(colors: [PP.blueSoft, PP.background], startPoint: .top, endPoint: .bottom)
                .frame(height: 360)
        }
        .ignoresSafeArea()
    }
}

// MARK: - Domain styling

extension EnvelopeName {
    var tint: Color {
        switch self {
        case .food: return Color(light: 0xE8710A, dark: 0xFF9F43)
        case .commute: return Color(light: 0x6E4FE0, dark: 0x9B85FF)
        case .essentials: return Color(light: 0x1570EF, dark: 0x5EA1FF)
        case .lifestyle: return Color(light: 0xC6338F, dark: 0xF06CC0)
        case .buffer: return Color(light: 0x0A8A89, dark: 0x2DD4CF)
        case .goalPocket: return PP.success
        }
    }
}

extension KYCLevel {
    var shortName: String {
        switch self {
        case .minKYC: return "Min-KYC · ₹10k cap"
        case .fullKYC: return "Full-KYC · ₹2L cap"
        }
    }
}

extension TrustMode {
    var displayName: String {
        switch self {
        case .advise: return "Advise"
        case .copilot: return "Co-pilot"
        case .autopilot: return "Autopilot"
        }
    }

    var symbolName: String {
        switch self {
        case .advise: return "lightbulb.fill"
        case .copilot: return "person.2.fill"
        case .autopilot: return "airplane"
        }
    }
}

// MARK: - Dates from the backend (Python isoformat)

enum PPDate {
    static func parse(_ iso: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: iso) { return date }
        let plain = ISO8601DateFormatter()
        let trimmed = iso.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        return plain.date(from: trimmed)
    }
}
