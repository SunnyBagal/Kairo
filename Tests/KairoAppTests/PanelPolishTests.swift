import AppKit
import Foundation
@testable import KairoCore
import Testing
@testable import KairoApp

/// The panel uses bundled logos, local overrides, and symbol fallbacks.
@Suite(.serialized) @MainActor struct PanelPolishTests {
    @Test func providerTabsGetOriginalSymbolsNotLetterBadges() {
        let panel = PanelBuilder.build(readings: [], history: [], enabled: ["claude", "codex", "grok", "antigravity"],
                                       calendar: nil, now: Date())
        for id in ["claude", "codex", "grok", "antigravity"] {
            #expect(panel.tabs.first { $0.id == id }?.symbol != nil, "\(id)")
        }
        #expect(ProviderStyle.symbol("someone-new") == nil)  // falls back to the letter badge
    }

    @Test func userLogoFilesAreUsedWhenPresent() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kairo-logos-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir); LogoStore.folder = PetPaths.default().root.appendingPathComponent("logos"); LogoStore.reload() }
        let img = NSImage(size: NSSize(width: 8, height: 8))
        img.lockFocus(); NSColor.red.setFill(); NSRect(x: 0, y: 0, width: 8, height: 8).fill(); img.unlockFocus()
        let tiff = try #require(img.tiffRepresentation)
        let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("Codex.PNG"))
        try Data("not an image".utf8).write(to: dir.appendingPathComponent("grok.png"))

        LogoStore.folder = dir
        LogoStore.reload()
        let custom = try #require(LogoStore.image(for: "codex"))  // case-insensitive name and extension
        #expect(LogoStore.resolved("codex", scheme: .dark) === custom)
        #expect(LogoStore.resolved("codex", scheme: .light) === custom)
        #expect(LogoStore.image(for: "grok") == nil)   // unreadable file: ignored, symbol used
        #expect(LogoStore.image(for: "claude") == nil)
    }

    @Test func providerMarksAreVisibleInBothAppearances() throws {
        let previous = LogoStore.folder
        defer { LogoStore.folder = previous; LogoStore.reload() }
        LogoStore.folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sources/KairoApp/Resources/logos").standardizedFileURL
        LogoStore.reload()

        for id in ["claude", "codex", "grok", "gemini", "antigravity"] {
            let light = try #require(LogoStore.resolved(id, scheme: .light))
            let dark = try #require(LogoStore.resolved(id, scheme: .dark))
            for mark in [light, dark] {
                let tiff = try #require(mark.tiffRepresentation)
                let pixels = try #require(NSBitmapImageRep(data: tiff))
                let visible = stride(from: 0, to: pixels.pixelsHigh, by: 4).contains { y in
                    stride(from: 0, to: pixels.pixelsWide, by: 4).contains { x in
                        (pixels.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5
                    }
                }
                #expect(visible, "Empty logo for \(id)")
            }
            if id == "codex" || id == "grok" {
                #expect(light !== dark)
            }
        }
    }

    @Test func detailFillTracksRemainingQuota() {
        #expect(PaceMeter.remainingFraction(used: 9) == 0.91)
        #expect(PaceMeter.remainingFraction(used: 0) == 1)
        #expect(PaceMeter.remainingFraction(used: 100) == 0)
        #expect(PaceMeter.remainingFraction(used: 110) == 0)
    }

    @Test func theNotchSitsWhereAnEvenPaceWouldBe() {
        let deficit = Pace(kind: .deficit, percent: 14, runsOutAt: nil, text: "14% in deficit · Runs out in 18h")
        let reserve = Pace(kind: .reserve, percent: 5, runsOutAt: nil, text: "5% in reserve · Lasts until reset")
        #expect(PaceMeter.evenPace(used: 87, pace: deficit) == 73)
        #expect(PaceMeter.evenPace(used: 11, pace: reserve) == 16)
        #expect(PaceMeter.evenPace(used: 98, pace: reserve) == 100)  // clamped
        #expect(PaceMeter.evenPace(used: 50, pace: nil) == nil)
    }

    @Test func headerSubtitleReadsAsOneSentence() {
        #expect(HeaderView.subtitle(label: "Work", status: "Updated 3 min ago") == "Work, updated 3 min ago")
        #expect(HeaderView.subtitle(label: nil, status: "Updated 3 min ago") == "Updated 3 min ago")
    }
}
