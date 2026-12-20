import AppKit
import SwiftUI

@main
enum GlassPanelTests {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        // A hidden button spanning all displays makes the test independent of
        // pointer movements. Its transparent test panel sits below the screens.
        let displays = NSScreen.screens.reduce(NSRect.null) { $0.union($1.frame) }
        let bounds = displays.insetBy(dx: -100, dy: -100)
        let parent = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        let button = NSStatusBarButton(frame: NSRect(origin: .zero, size: bounds.size))
        parent.contentView?.addSubview(button)
        let panel = GlassPanel()

        func open() {
            panel.show(Color.clear.frame(width: 60, height: 20), under: button)
            precondition(panel.isShown)
        }
        func resignKey() {
            let window = app.windows.first { $0.level == .popUpMenu && $0.isVisible }!
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        }

        open()
        resignKey()
        guard panel.isShown else {
            print("FAIL: focus loss over the icon must leave dismissal to the menu bar button")
            exit(1)
        }
        panel.close()
        precondition(!panel.isShown)
        open()
        panel.close()
        precondition(!panel.isShown, "Dismissing during the entrance must take effect immediately")

        parent.setFrameOrigin(NSPoint(x: bounds.maxX + 100, y: bounds.minY))
        open()
        resignKey()
        precondition(!panel.isShown, "Focus loss away from the icon should dismiss the panel")
        print("Panel focus and immediate dismissal checks passed")
    }
}
