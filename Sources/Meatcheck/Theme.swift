import AppKit
import SwiftUI

/// Shared modern visual system for Meatcheck's dialogs and popovers (macOS 13+, zero external dependencies).
/// Supports both Light and Dark appearances with layered translucent surfaces, crisp hairlines, and tactile buttons.
enum MeatTheme {
    static let cardRadius: CGFloat = 13
    static let controlRadius: CGFloat = 9
    static let windowMinWidth: CGFloat = 440
    static let windowMinHeight: CGFloat = 460
}

/// Native macOS translucent backdrop for frameless/transparent-titlebar windows.
struct WindowVibrancyBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .windowBackground

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
    }
}

/// Elevated rounded card with subtle fill and hairline stroke.
struct MeatCard<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder var content: () -> Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(padding)
        .background(
            RoundedRectangle(cornerRadius: MeatTheme.cardRadius, style: .continuous)
                .fill(scheme == .dark ? Color.white.opacity(0.05) : Color.white.opacity(0.72))
        )
        .overlay(
            RoundedRectangle(cornerRadius: MeatTheme.cardRadius, style: .continuous)
                .strokeBorder(scheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.08), lineWidth: 1)
        )
    }
}

/// Section label above a card group.
struct SectionLabel: View {
    let title: String
    var systemImage: String? = nil

    var body: some View {
        HStack(spacing: 5) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(title.uppercased())
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.6)
        }
        .foregroundStyle(.secondary)
        .padding(.leading, 4)
    }
}

/// Compact tinted capsule pill for status indicators, modes, and project names.
struct StatusPill: View {
    let text: String
    var color: Color = .secondary
    var systemImage: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 9.5, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .foregroundStyle(color == .secondary ? Color.secondary : color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(
            Capsule()
                .fill(color == .secondary ? Color.primary.opacity(0.07) : color.opacity(0.14))
        )
        .overlay(
            Capsule()
                .strokeBorder(color == .secondary ? Color.primary.opacity(0.06) : color.opacity(0.24), lineWidth: 0.75)
        )
    }
}

/// Tinted circular/squircle icon container for hero/empty/permission states.
struct IconBadge: View {
    let systemName: String
    var color: Color = .accentColor
    var size: CGFloat = 40

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(color.opacity(0.14))
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .strokeBorder(color.opacity(0.26), lineWidth: 1)
            Image(systemName: systemName)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(color)
        }
        .frame(width: size, height: size)
    }
}

/// Tactile primary button with smooth hover and pressed feedback.
struct MeatPrimaryButtonStyle: ButtonStyle {
    var tint: Color = .accentColor
    var fullWidth: Bool = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        MeatPrimaryButtonBody(configuration: configuration, tint: tint, fullWidth: fullWidth, isEnabled: isEnabled)
    }

    private struct MeatPrimaryButtonBody: View {
        let configuration: Configuration
        let tint: Color
        let fullWidth: Bool
        let isEnabled: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(isEnabled ? 1 : 0.65))
                .lineLimit(1)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .frame(maxWidth: fullWidth ? .infinity : nil)
                .background(
                    RoundedRectangle(cornerRadius: MeatTheme.controlRadius, style: .continuous)
                        .fill(tint.opacity(isEnabled ? (hovering ? 0.92 : 1.0) : 0.32))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MeatTheme.controlRadius, style: .continuous)
                        .strokeBorder(Color.white.opacity(isEnabled ? 0.16 : 0.05), lineWidth: 0.75)
                )
                .scaleEffect(configuration.isPressed ? 0.985 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.12), value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

/// Soft secondary button for non-destructive / auxiliary actions.
struct MeatSecondaryButtonStyle: ButtonStyle {
    var fullWidth: Bool = false
    var compact: Bool = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        MeatSecondaryButtonBody(configuration: configuration, fullWidth: fullWidth, compact: compact, isEnabled: isEnabled)
    }

    private struct MeatSecondaryButtonBody: View {
        let configuration: Configuration
        let fullWidth: Bool
        let compact: Bool
        let isEnabled: Bool
        @Environment(\.colorScheme) private var scheme
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: compact ? 11.5 : 12.5, weight: .medium))
                .foregroundStyle(isEnabled ? .primary : .secondary)
                .padding(.horizontal, compact ? 9 : 12)
                .padding(.vertical, compact ? 5 : 7)
                .frame(maxWidth: fullWidth ? .infinity : nil)
                .background(
                    RoundedRectangle(cornerRadius: compact ? 7 : MeatTheme.controlRadius, style: .continuous)
                        .fill(Color.primary.opacity(hovering && isEnabled ? (scheme == .dark ? 0.14 : 0.10) : (scheme == .dark ? 0.08 : 0.055)))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: compact ? 7 : MeatTheme.controlRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.10 : 0.08), lineWidth: 0.75)
                )
                .scaleEffect(configuration.isPressed ? 0.985 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.12), value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

/// Subtle ghost pill button for footer actions in popovers and headers.
struct MeatGhostButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        MeatGhostButtonBody(configuration: configuration, isEnabled: isEnabled)
    }

    private struct MeatGhostButtonBody: View {
        let configuration: Configuration
        let isEnabled: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(isEnabled ? (hovering ? .primary : .secondary) : .tertiary)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(hovering && isEnabled ? 0.08 : 0))
                )
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.1), value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

/// Smooth horizontal juice reserve meter echoing the pet's green -> orange -> red palette.
struct JuiceReserveBar: View {
    let level: Double?

    var body: some View {
        GeometryReader { geo in
            let fraction = level.map { max(0.08, min(1, $0)) } ?? 0
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.08))
                if let level {
                    Capsule()
                        .fill(PetColors.juice(level).gradient)
                        .frame(width: geo.size.width * fraction)
                }
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}
