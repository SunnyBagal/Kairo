// Owner: Bunny / UI lane (t2w). v0.1.1 menu bar item: Show/Hide Pet, Open Panel, Pause Alerts for 1 Hour,
// Launch at Login, About AgentPet, Quit. The app stays reachable (and quittable) while the pet is hidden.
import AppKit
import PetCore

/// Launch at login is owned by the app (SMAppService.mainApp, Artu 1); the menu only reads and toggles it.
struct LoginItemHooks {
    var isEnabled: () -> Bool
    var setEnabled: (Bool) -> Void
    /// Non-nil when the toggle cannot work here (e.g. a bare `.build` binary instead of AgentPet.app).
    var unavailableReason: () -> String? = { nil }
}

/// A monochrome template glyph made from the built-in original dragon (never a company logo, never the
/// personal skin): the first idle frame, cropped to its drawn pixels, scaled with nearest-neighbour,
/// every opaque pixel painted black so macOS tints it for light and dark menu bars.
enum MenuBarGlyph {
    static let pointHeight: CGFloat = 16

    static func make(from frame: CGImage?) -> NSImage {
        let size = NSSize(width: 22, height: pointHeight)
        let image = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            guard let src = frame, let cropped = cropToOpaque(src) else {
                // Fallback: a plain rounded blob (still our own shape).
                NSColor.black.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 3, dy: 2)).fill()
                return true
            }
            let w = CGFloat(cropped.width), h = CGFloat(cropped.height)
            let s = min(rect.width / w, rect.height / h)
            let dst = CGRect(x: rect.midX - w * s / 2, y: rect.midY - h * s / 2, width: w * s, height: h * s)
            ctx.interpolationQuality = .none
            ctx.draw(cropped, in: dst)
            ctx.setBlendMode(.sourceIn)  // keep the dragon's alpha, paint it solid black
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fill(dst)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "AgentPet"
        return image
    }

    /// Crops to the bounding box of pixels with alpha > 40.
    static func cropToOpaque(_ img: CGImage) -> CGImage? {
        let w = img.width, h = img.height
        var alpha = [UInt8](repeating: 0, count: w * h)
        let ok = alpha.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
            else { return false }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h { for x in 0..<w where alpha[y * w + x] > 40 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        guard maxX >= 0 else { return nil }
        // Rows in the bitmap are top-first, which is also CGImage.cropping's coordinate space.
        return img.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
    }
}

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private(set) var statusItem: NSStatusItem?
    private weak var pet: PetController?
    let glyph: NSImage

    init(pet: PetController, glyphFrame: CGImage?) {
        self.pet = pet
        glyph = MenuBarGlyph.make(from: glyphFrame)
        super.init()
    }

    func install() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = glyph
        item.button?.toolTip = "AgentPet"
        item.button?.setAccessibilityLabel("AgentPet")
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        statusItem = item
    }

    /// Screen rect of the menu bar button, for anchoring the panel when the pet is hidden.
    var buttonScreenRect: NSRect? {
        guard let button = statusItem?.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    // Rebuilt each time it opens, so every title and checkbox is current.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for item in items() { menu.addItem(item) }
    }

    func items() -> [NSMenuItem] {
        guard let pet else { return [] }
        var out: [NSMenuItem] = []
        out.append(ClosureMenuItem(title: pet.isPetHidden ? "Show Pet" : "Hide Pet") { [weak pet] in
            guard let pet else { return }
            pet.isPetHidden ? pet.showPet() : pet.hidePet()
        })
        out.append(ClosureMenuItem(title: "Open Panel") { [weak pet] in pet?.openPanel() })
        out.append(.separator())

        if let until = pet.alertsPausedUntil {
            out.append(ClosureMenuItem(title: "Resume Alerts (paused until \(UsageFormat.hhmm(until)))") { [weak pet] in
                pet?.resumeAlerts()
            })
        } else {
            out.append(ClosureMenuItem(title: "Pause Alerts for 1 Hour") { [weak pet] in pet?.pauseAlerts(for: 3600) })
        }

        let login = ClosureMenuItem(title: "Launch at Login") { [weak pet] in
            guard let hooks = pet?.loginItem else { return }
            hooks.setEnabled(!hooks.isEnabled())
        }
        if let hooks = pet.loginItem {
            let reason = hooks.unavailableReason()
            login.state = reason == nil && hooks.isEnabled() ? .on : .off
            login.isEnabled = reason == nil
            login.toolTip = reason
        } else {
            login.isEnabled = false
            login.toolTip = "Available in AgentPet.app"
        }
        out.append(login)
        out.append(.separator())

        out.append(ClosureMenuItem(title: "About AgentPet") { [weak self] in self?.showAbout() })
        let quit = ClosureMenuItem(title: "Quit AgentPet") { [weak pet] in pet?.onQuit() }
        quit.keyEquivalent = "q"
        out.append(quit)
        return out
    }

    func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        let icon = NSImage(size: NSSize(width: 128, height: 128))
        if let frame = pet?.builtInGlyphFrame {
            icon.addRepresentation(NSBitmapImageRep(cgImage: frame))
        }
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "AgentPet",
            .applicationVersion: agentPetVersion,
            .version: "",
            .applicationIcon: icon,
            .credits: NSAttributedString(string: "An original pixel dragon that watches your AI agent usage.",
                                         attributes: [.font: NSFont.systemFont(ofSize: 11),
                                                      .foregroundColor: NSColor.secondaryLabelColor]),
        ])
    }
}
