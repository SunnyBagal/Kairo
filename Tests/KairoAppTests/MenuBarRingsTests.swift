import AppKit
import Foundation
import KairoCore
import Testing
@testable import KairoApp

/// The menu bar icon: concentric usage rings (outer = 5-hour, inner = weekly) for the agent whose panel tab
/// the user opened last.
@Suite @MainActor struct MenuBarRingsTests {
    let now = ISO8601.parse("2026-12-08T12:00:00Z")!

    func reading(_ provider: String, _ kind: String, _ percent: Double, account: String = "a@example.com",
                 label: String? = nil) -> UsageReading {
        UsageReading(provider: provider, accountId: account, label: label ?? provider.capitalized, windowKind: kind,
                     usedPercent: percent, resetsAt: now.addingTimeInterval(3_600), fetchedAt: now, freshness: .fresh)
    }

    var readings: [UsageReading] {
        [reading("claude", "5h", 42, account: "work@example.com", label: "Claude Work"),
         reading("claude", "weekly", 18, account: "work@example.com", label: "Claude Work"),
         reading("codex", "5h", 7), reading("codex", "weekly", 63)]
    }

    func defaults() -> UserDefaults {
        let suite = "kairo-menubar-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        return d
    }

    @Test func showsTheLastOpenedProviderTab() throws {
        let model = UsagePanelModel(defaults: defaults())
        model.update(readings: readings, threshold: 90, lastRefresh: now)
        let panel = model.model(now: now)

        // Nothing opened yet: the first provider tab.
        let first = try #require(MenuBarGauge.pick(from: panel, provider: model.lastProvider, accountIndex: model.accountIndex))
        #expect(first.provider == panel.tabs.first { !UsagePanelModel.nonProviderTabs.contains($0.id) }?.id)

        model.selectedTab = "codex"
        let codex = try #require(MenuBarGauge.pick(from: panel, provider: model.lastProvider, accountIndex: model.accountIndex))
        #expect(codex.provider == "codex" && codex.fiveHour == 7 && codex.weekly == 63)
        #expect(codex.summary == "Codex: 5-hour 7%, weekly 63%")

        model.selectedTab = "claude"
        let claude = try #require(MenuBarGauge.pick(from: panel, provider: model.lastProvider, accountIndex: model.accountIndex))
        #expect(claude.provider == "claude" && claude.fiveHour == 42 && claude.weekly == 18)

        // Overview and Calendar don't change which agent the rings show.
        model.selectedTab = "overview"
        model.selectedTab = "calendar"
        #expect(model.lastProvider == "claude")
    }

    @Test func anOverviewRowClickCountsAsChecking() throws {
        let model = UsagePanelModel(defaults: defaults())
        model.update(readings: readings, threshold: 90, lastRefresh: now)
        let panel = model.model(now: now)
        let row = try #require(panel.overview.first { $0.tab == "codex" })
        model.select(row: row, in: panel)
        #expect(model.lastProvider == "codex")
    }

    @Test func theLastProviderSurvivesARelaunch() {
        let d = defaults()
        UsagePanelModel(defaults: d).selectedTab = "codex"
        #expect(UsagePanelModel(defaults: d).lastProvider == "codex")
    }

    @Test func aProviderThatIsGoneFallsBackToTheFirstTab() throws {
        let panel = PanelBuilder.build(readings: readings, history: [], enabled: nil, calendar: nil, now: now)
        let gauge = try #require(MenuBarGauge.pick(from: panel, provider: "devin", accountIndex: [:]))
        #expect(gauge.provider == panel.tabs.first { !UsagePanelModel.nonProviderTabs.contains($0.id) }?.id)
        let none = PanelBuilder.build(readings: [], history: [], enabled: [], calendar: nil, now: now)
        #expect(MenuBarGauge.pick(from: none, provider: "claude", accountIndex: [:]) == nil)
    }

    @Test func thePickedAccountWinsOnAMultiAccountPage() throws {
        let both = readings + [reading("claude", "5h", 88, account: "me@example.com", label: "Claude Personal"),
                               reading("claude", "weekly", 71, account: "me@example.com", label: "Claude Personal")]
        let panel = PanelBuilder.build(readings: both, history: [], enabled: nil, calendar: nil, now: now)
        let page = try #require(panel.providers.first { $0.provider == "claude" })
        let work = try #require(page.accounts.firstIndex { $0.label == "Work" })
        let personal = try #require(page.accounts.firstIndex { $0.label == "Personal" })
        #expect(MenuBarGauge.pick(from: panel, provider: "claude", accountIndex: ["claude": work])?.fiveHour == 42)
        #expect(MenuBarGauge.pick(from: panel, provider: "claude", accountIndex: ["claude": personal])?.weekly == 71)
    }

    @Test func ringFractionsAreClamped() {
        #expect(UsageRingsGlyph.fraction(nil) == nil)
        #expect(UsageRingsGlyph.fraction(.nan) == nil)
        #expect(UsageRingsGlyph.fraction(-5) == 0)
        #expect(UsageRingsGlyph.fraction(42) == 0.42)
        #expect(UsageRingsGlyph.fraction(130) == 1)
    }

    /// Alpha at a point on a ring, in points from the centre (y up), rendered at 2x.
    func alpha(_ image: NSImage, dx: CGFloat, dy: CGFloat) -> CGFloat {
        let scale: CGFloat = 2
        let w = Int(image.size.width * scale), h = Int(image.size.height * scale)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        let x = Int((image.size.width / 2 + dx) * scale), y = Int((image.size.height / 2 - dy) * scale)
        return rep.colorAt(x: x, y: y)?.alphaComponent ?? 0
    }

    @Test func outerRingIsFiveHourInnerRingIsWeekly() {
        let o = UsageRingsGlyph.outerRadius, i = UsageRingsGlyph.innerRadius
        // 5-hour 30 %: the outer ring is solid at 1-2 o'clock and only a track at 6 o'clock.
        // Weekly 80 %: the inner ring is solid at 6 o'clock and a track at 11 o'clock.
        let image = UsageRingsGlyph.make(fiveHour: 30, weekly: 80)
        #expect(image.isTemplate && image.size == UsageRingsGlyph.size)
        let solid: CGFloat = 0.9, track: (CGFloat) -> Bool = { $0 > 0.1 && $0 < 0.5 }
        #expect(alpha(image, dx: o * 0.7, dy: o * 0.7) > solid)
        #expect(track(alpha(image, dx: 0, dy: -o)))
        #expect(alpha(image, dx: 0, dy: -i) > solid)
        #expect(track(alpha(image, dx: -i * 0.5, dy: i * 0.87)))
        // No values: only the tracks; the centre and the gap between the rings stay clear.
        let empty = UsageRingsGlyph.make(fiveHour: nil, weekly: nil)
        #expect(track(alpha(empty, dx: o, dy: 0)) && track(alpha(empty, dx: i, dy: 0)))
        #expect(alpha(empty, dx: 0, dy: 0) < 0.05)
        #expect(alpha(empty, dx: (o + i) / 2, dy: 0) < 0.05)
        // Full: the whole outer ring is solid.
        let full = UsageRingsGlyph.make(fiveHour: 100, weekly: 0)
        #expect(alpha(full, dx: 0, dy: -o) > solid && track(alpha(full, dx: 0, dy: -i)))
    }
}
