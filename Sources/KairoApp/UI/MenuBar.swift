// Owner: Bunny / UI lane (t2w). v0.1.1 menu bar item: Show/Hide Pet, Open Panel, Pause Alerts for 1 Hour,
// Launch at Login, About Kairo, Quit. The app stays reachable (and quittable) while the pet is hidden.
import AppKit
import KairoCore
import Observation

/// Launch at login is owned by the app (SMAppService.mainApp, Artu 1); the menu only reads and toggles it.
struct LoginItemHooks {
    var isEnabled: () -> Bool
    var setEnabled: (Bool) -> Void
    /// Non-nil when the toggle cannot work here (e.g. a bare `.build` binary instead of Kairo.app).
    var unavailableReason: () -> String? = { nil }
}

/// What the menu bar rings show: one agent's 5-hour and weekly used %, for the account its panel page shows.
struct MenuBarGauge: Equatable {
    var provider: String
    /// The tab title ("Claude", "Codex").
    var name: String
    var fiveHour: Double?
    var weekly: Double?

    /// The last provider tab the user opened, else the first provider tab. On a page with several accounts
    /// (Claude Personal / Work), the account picked on that page; with none picked, the first one with data.
    static func pick(from panel: PanelModel, provider: String?, accountIndex: [String: Int]) -> MenuBarGauge? {
        let tabs = panel.tabs.filter { !UsagePanelModel.nonProviderTabs.contains($0.id) }
        guard let tab = tabs.first(where: { $0.id == provider }) ?? tabs.first else { return nil }
        let rows = panel.overview.filter { $0.tab == tab.id }
        var row = rows.first { $0.fiveHourPercent != nil || $0.weeklyPercent != nil } ?? rows.first
        if let i = accountIndex[tab.id], let page = panel.providers.first(where: { $0.provider == tab.id }),
           page.accounts.indices.contains(i), let picked = rows.first(where: { $0.accountKey == page.accounts[i].id }) {
            row = picked
        }
        return MenuBarGauge(provider: tab.id, name: tab.title, fiveHour: row?.fiveHourPercent, weekly: row?.weeklyPercent)
    }

    /// "Claude: 5-hour 42%, weekly 18%".
    var summary: String {
        "\(name): 5-hour \(UsageFormat.percent(fiveHour)), weekly \(UsageFormat.percent(weekly))"
    }
}

/// The menu bar icon: two concentric rings, filled clockwise from 12 o'clock by used %. Outer ring = the
/// 5-hour window, inner ring = the weekly window. A faint full track shows the empty part (and is all that
/// shows without a value). A template image, so macOS tints it for light and dark menu bars.
enum UsageRingsGlyph {
    static let size = NSSize(width: 18, height: 18)
    static let lineWidth: CGFloat = 2.2
    static let outerRadius: CGFloat = 7.6
    static let innerRadius: CGFloat = 4.0
    static let trackAlpha: CGFloat = 0.28

    static func make(fiveHour: Double?, weekly: Double?) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            let center = NSPoint(x: rect.midX, y: rect.midY)
            ring(center: center, radius: outerRadius, fraction: fraction(fiveHour))
            ring(center: center, radius: innerRadius, fraction: fraction(weekly))
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Kairo usage"
        return image
    }

    /// Used % as 0...1; nil without a value.
    static func fraction(_ percent: Double?) -> Double? {
        guard let percent, percent.isFinite else { return nil }
        return min(1, max(0, percent / 100))
    }

    private static func ring(center: NSPoint, radius: CGFloat, fraction: Double?) {
        let track = NSBezierPath()
        track.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
        track.lineWidth = lineWidth
        NSColor.black.withAlphaComponent(trackAlpha).setStroke()
        track.stroke()
        guard let fraction, fraction > 0 else { return }
        let arc = NSBezierPath()
        if fraction >= 1 {
            arc.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
        } else {
            arc.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - 360 * CGFloat(fraction),
                          clockwise: true)
            arc.lineCapStyle = .round
        }
        arc.lineWidth = lineWidth
        NSColor.black.setStroke()
        arc.stroke()
    }
}

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private(set) var statusItem: NSStatusItem?
    private weak var pet: PetController?
    /// What the rings show now; nil before the first draw.
    private(set) var gauge: MenuBarGauge?
    private var drawn = false

    /// `glyphFrame` is no longer drawn (the icon is the usage rings); kept so the caller is unchanged.
    init(pet: PetController, glyphFrame: CGImage?) {
        self.pet = pet
        super.init()
    }

    func install() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        statusItem = item
        observeUsage()
    }

    /// Redraws the rings whenever the readings, the enabled providers, the last opened provider tab or the
    /// picked account change (Observation; re-armed after each change).
    private func observeUsage() {
        guard let model = pet?.panelModel else { return }
        withObservationTracking {
            let gauge = MenuBarGauge.pick(from: model.model(), provider: model.lastProvider, accountIndex: model.accountIndex)
            apply(gauge)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeUsage() }
        }
    }

    private func apply(_ new: MenuBarGauge?) {
        guard !drawn || new != gauge, let button = statusItem?.button else { return }
        drawn = true
        gauge = new
        button.image = UsageRingsGlyph.make(fiveHour: new?.fiveHour, weekly: new?.weekly)
        let text = new.map { "Kairo · \($0.summary)" } ?? "Kairo"
        button.toolTip = new == nil ? text : text + "\nOuter ring: 5-hour · inner ring: weekly"
        button.setAccessibilityLabel(text)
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
            login.toolTip = "Available in Kairo.app"
        }
        out.append(login)
        out.append(.separator())

        out.append(ClosureMenuItem(title: "About Kairo") { [weak self] in self?.showAbout() })
        let quit = ClosureMenuItem(title: "Quit Kairo") { [weak pet] in pet?.onQuit() }
        quit.keyEquivalent = "q"
        out.append(quit)
        return out
    }

    func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        // The app icon (the kraken, Contents/Resources/Kairo.icns) when Kairo runs as Kairo.app; the built-in
        // dragon for a bare `.build` binary, which has no icon file.
        let icon: NSImage
        if let file = Bundle.main.url(forResource: "Kairo", withExtension: "icns"), let appIcon = NSImage(contentsOf: file) {
            icon = appIcon
        } else {
            icon = NSImage(size: NSSize(width: 128, height: 128))
            if let frame = pet?.builtInGlyphFrame {
                icon.addRepresentation(NSBitmapImageRep(cgImage: frame))
            }
        }
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Kairo",
            .applicationVersion: kairoVersion,
            .version: "",
            .applicationIcon: icon,
            .credits: NSAttributedString(string: "An original pixel dragon that watches your AI agent usage.",
                                         attributes: [.font: NSFont.systemFont(ofSize: 11),
                                                      .foregroundColor: NSColor.secondaryLabelColor]),
        ])
    }
}
