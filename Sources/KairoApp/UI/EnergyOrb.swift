// Owner: Grok (t2y). Original teal-and-copper energy orb and the drag landing ring.
// Drawn here. No sprite-sheet cell and no third-party character art.
import AppKit

enum EnergyOrb {
    private static func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat) -> CGColor {
        CGColor(red: r / 255, green: g / 255, blue: b / 255, alpha: a)
    }

    static func image(for beat: OrbBeat) -> CGImage? {
        let size = 128
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let mid = CGPoint(x: 64, y: 64)
        let glaze = rgba(152, 187, 168, 1)
        let copper = rgba(177, 94, 75, 1)
        switch beat {
        case .charge:
            fill(ctx, mid, radius: 16, color: rgba(57, 104, 105, 0.55))
            fill(ctx, mid, radius: 7, color: copper)
        case .reveal:
            fill(ctx, mid, radius: 40, color: rgba(152, 187, 168, 0.35))
            stroke(ctx, mid, radius: 30, color: copper, width: 3)
            fill(ctx, mid, radius: 14, color: glaze)
            fill(ctx, mid, radius: 5, color: copper)
        case .dissolve:
            stroke(ctx, mid, radius: 36, color: rgba(57, 104, 105, 0.35), width: 2)
            stroke(ctx, mid, radius: 22, color: rgba(177, 94, 75, 0.25), width: 1.5)
        }
        return ctx.makeImage()
    }

    private static func fill(_ ctx: CGContext, _ center: CGPoint, radius: CGFloat, color: CGColor) {
        ctx.setFillColor(color)
        ctx.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }

    private static func stroke(_ ctx: CGContext, _ center: CGPoint, radius: CGFloat, color: CGColor, width: CGFloat) {
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }
}

/// Landing spot while a drag is choosing a destination. A ring, not a sprite frame.
@MainActor
final class DestinationMarker: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 128, height: 128),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        // No .fullScreenAuxiliary: the ring stays out of other apps' full-screen Spaces.
        collectionBehavior = [.stationary, .ignoresCycle]
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        contentView = DestinationMarkerView()
    }

    func place(at origin: NSPoint, size: NSSize) {
        setFrame(NSRect(origin: origin, size: size), display: true)
        orderFrontRegardless()
    }

    func hideMarker() { orderOut(nil) }
}

private final class DestinationMarkerView: NSView {
    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds.insetBy(dx: 8, dy: 8)
        ctx.setStrokeColor(CGColor(red: 57.0 / 255, green: 104.0 / 255, blue: 105.0 / 255, alpha: 0.95))
        ctx.setLineWidth(2)
        ctx.strokeEllipse(in: rect)
        ctx.setStrokeColor(CGColor(red: 177.0 / 255, green: 94.0 / 255, blue: 75.0 / 255, alpha: 0.9))
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: rect.insetBy(dx: 7, dy: 7))
    }
}
