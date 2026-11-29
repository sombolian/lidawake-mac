// Draws the LidAwake app icon (1024×1024 PNG): a night-to-day gradient tile with a
// white laptop and a warm sun. Usage: make-icon out.png
import AppKit

let size = 1024.0
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png"

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// Tile (Apple's icon grid: 824pt body with ~100pt margin)
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let path = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
NSGradient(colors: [
    NSColor(srgbRed: 0.09, green: 0.11, blue: 0.27, alpha: 1), // night
    NSColor(srgbRed: 0.24, green: 0.25, blue: 0.62, alpha: 1),
    NSColor(srgbRed: 0.98, green: 0.55, blue: 0.29, alpha: 1), // sunrise
])!.draw(in: path, angle: 90 + 180)

// Soft glow behind the sun
let sunCenter = NSPoint(x: 700, y: 690)
NSGradient(colors: [NSColor(srgbRed: 1, green: 0.85, blue: 0.4, alpha: 0.55), .clear])!
    .draw(fromCenter: sunCenter, radius: 0, toCenter: sunCenter, radius: 230, options: [])

func symbol(_ name: String, _ pt: Double, _ weight: NSFont.Weight, _ color: NSColor) -> NSImage {
    let cfg = NSImage.SymbolConfiguration(pointSize: pt, weight: weight)
        .applying(.init(hierarchicalColor: color))
    return NSImage(systemSymbolName: name, accessibilityDescription: nil)!.withSymbolConfiguration(cfg)!
}

let sun = symbol("sun.max.fill", 210, .semibold, NSColor(srgbRed: 1, green: 0.84, blue: 0.3, alpha: 1))
sun.draw(at: NSPoint(x: sunCenter.x - sun.size.width / 2, y: sunCenter.y - sun.size.height / 2),
         from: .zero, operation: .sourceOver, fraction: 1)

let laptop = symbol("laptopcomputer", 400, .medium, .white)
laptop.draw(at: NSPoint(x: 512 - laptop.size.width / 2 - 30, y: 250), from: .zero, operation: .sourceOver, fraction: 1)

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
