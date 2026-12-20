import AppKit
import SwiftUI

// Only the contents move. The window, hit area and preferred size are final
// from the first frame, even if another click interrupts the entrance.
private struct PanelEntrance<Content: View>: View {
    let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presented = false

    var body: some View {
        content
            .scaleEffect(presented || reduceMotion ? 1 : 0.88, anchor: .top)
            .offset(y: presented || reduceMotion ? 0 : -5)
            .animation(.spring(response: 0.30, dampingFraction: 0.76), value: presented)
            .opacity(presented ? 1 : 0)
            .animation(.easeOut(duration: 0.13), value: presented)
            .onAppear { presented = true }
    }
}

/// The menu bar panel's window: a borderless, see-through panel that hangs under the
/// status item and goes away like a popover (click elsewhere, switch app, or press Esc).
/// The SwiftUI content draws the glass slab itself, so the window has no chrome of its own.
final class GlassPanel {
    private final class Window: NSPanel {
        var onCancel: (() -> Void)?
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { onCancel?() }
    }

    private var window: Window?
    private var anchor = NSRect.zero
    private var sizeObservation: NSKeyValueObservation?
    private var clickMonitor: Any?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    /// Space between the menu bar and the top of the panel.
    private let gap: CGFloat = 7
    /// Clear margin beside and below the content, so its soft shadow is not cut off at the window edge.
    /// Above it the margin is only the gap, so the window never covers the menu bar.
    private let margin: CGFloat = 24

    var isShown: Bool { window?.isVisible == true }

    func show(_ content: some View, under button: NSStatusBarButton) {
        close()
        guard let buttonWindow = button.window else { return }
        anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))

        let host = NSHostingController(rootView: PanelEntrance(content: content)
            .padding([.horizontal, .bottom], margin)
            .padding(.top, gap))
        host.sizingOptions = [.preferredContentSize]

        let window = Window(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = !LidStyle.slabDrawsOwnShadow
        window.allowsToolTipsWhenApplicationIsInactive = true // the app is usually inactive while this is open
        window.level = .popUpMenu
        window.isMovable = false
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        window.animationBehavior = .none
        window.contentViewController = host
        window.onCancel = { [weak self] in self?.close() }
        self.window = window

        place(size: host.view.fittingSize)
        sizeObservation = host.observe(\.preferredContentSize, options: [.new]) { [weak self] host, _ in
            self?.place(size: host.preferredContentSize)
        }
        window.makeKeyAndOrderFront(nil)

        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.dismissUnlessOverButton()
        }
        watch(NotificationCenter.default, NSWindow.didResignKeyNotification, object: window)
        watch(NSWorkspace.shared.notificationCenter, NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    func close() {
        guard let window else { return }
        self.window = nil
        sizeObservation = nil
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        window.orderOut(nil)
        // A button inside the panel may be what closed it, so let its action finish before the view goes.
        DispatchQueue.main.async { window.contentViewController = nil }
    }

    private func dismissUnlessOverButton() {
        // The menu bar can take key focus before the button action arrives.
        // Let the button own that click so its toggle sees the open panel.
        guard !anchor.contains(NSEvent.mouseLocation) else { return }
        close()
    }

    private func watch(_ center: NotificationCenter, _ name: Notification.Name, object: AnyObject?) {
        let observer = center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
            if name == NSWindow.didResignKeyNotification { self?.dismissUnlessOverButton() }
            else { self?.close() }
        }
        observers.append((center, observer))
    }

    /// Keeps the panel centred under the status item, top edge fixed, inside the screen.
    private func place(size: NSSize) {
        guard let window, size.width > 0, size.height > 0 else { return }
        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
        var x = anchor.midX - size.width / 2
        if let visible = screen?.visibleFrame {
            x = min(max(x, visible.minX + 8 - margin), visible.maxX - size.width - 8 + margin)
        }
        let frame = NSRect(x: x.rounded(), y: (anchor.minY - size.height).rounded(),
                           width: size.width, height: size.height)
        if window.frame != frame {
            window.setFrame(frame, display: true)
        }
    }
}
