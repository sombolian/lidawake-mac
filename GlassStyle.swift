import AppKit
import SwiftUI

// The look shared by the menu bar panel and Settings: one smoky glass slab,
// with lighter glass pills on top of it and a single accent button.
// Liquid Glass needs macOS 26; this file holds every availability check and
// the stand-ins used on macOS 14 and 15.
enum LidStyle {
    static let slabRadius: CGFloat = 28
    static let blockRadius: CGFloat = 20
    static let barHeight: CGFloat = 46
    static let rowHeight: CGFloat = 42

    /// Glass casts its own shadow; the stand-in blur needs the window's.
    static var slabDrawsOwnShadow: Bool {
        if #available(macOS 26.0, *) { true } else { false }
    }
}

/// Blurs what is behind the window. Stands in for the glass slab before macOS 26.
private struct BehindWindowBlur: NSViewRepresentable {
    var cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        // A behind-window blur ignores SwiftUI clipping, so it is rounded with its own mask.
        view.maskImage = cornerRadius > 0 ? Self.mask(cornerRadius) : nil
    }

    private static func mask(_ radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

extension View {
    /// The surface of a floating panel.
    @ViewBuilder
    func lidSlab(cornerRadius: CGFloat = LidStyle.slabRadius) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            glassEffect(.regular, in: shape)
        } else {
            background { BehindWindowBlur(cornerRadius: cornerRadius) }
                .overlay {
                    if cornerRadius > 0 {
                        shape.strokeBorder(Color.primary.opacity(0.12)).allowsHitTesting(false)
                    }
                }
        }
    }

    /// A lighter glass island on a slab: bars, rows, labels.
    @ViewBuilder
    func lidGlass(in shape: some Shape, tint: Color? = nil) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular.tint(tint), in: shape)
        } else {
            background(tint ?? Color.primary.opacity(0.08), in: shape)
        }
    }

    /// A glass block with the standard rounded corners.
    func lidBlock() -> some View {
        lidGlass(in: RoundedRectangle(cornerRadius: LidStyle.blockRadius, style: .continuous))
    }

    /// The system's own glass style, for stock buttons and pop-up menus.
    @ViewBuilder
    func lidSystemGlass() -> some View {
        if #available(macOS 26.0, *) {
            buttonStyle(.glass).buttonBorderShape(.capsule)
        } else {
            buttonStyle(.bordered)
        }
    }
}

/// Turns a button's label into a glass pill that lifts on hover and dips when pressed.
struct LidGlassButtonStyle<S: Shape>: ButtonStyle {
    var shape: S
    var tint: Color?

    func makeBody(configuration: Configuration) -> some View {
        Pill(configuration: configuration, shape: shape, tint: tint)
    }

    private struct Pill: View {
        let configuration: Configuration
        let shape: S
        let tint: Color?
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .contentShape(shape)
                .overlay { shape.fill(Color.primary.opacity(hovering && isEnabled ? 0.07 : 0)).allowsHitTesting(false) }
                .lidGlass(in: shape, tint: tint)
                .opacity(isEnabled ? (configuration.isPressed ? 0.72 : 1) : 0.45)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.14), value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

extension ButtonStyle where Self == LidGlassButtonStyle<Capsule> {
    /// A capsule glass button.
    static var lidPill: Self { .init(shape: Capsule(), tint: nil) }
}

extension ButtonStyle where Self == LidGlassButtonStyle<Circle> {
    /// A round glass button for a single symbol.
    static var lidRound: Self { .init(shape: Circle(), tint: nil) }
    /// The one accent-coloured round button on a panel.
    static var lidAccent: Self { .init(shape: Circle(), tint: .accentColor) }
}

/// The symbol inside a round button.
struct LidRoundIcon: View {
    var symbol: String
    var diameter: CGFloat = 34
    var onAccent = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: diameter * 0.4, weight: .semibold))
            .foregroundStyle(onAccent ? Color.white : Color.primary)
            .frame(width: diameter, height: diameter)
    }
}
