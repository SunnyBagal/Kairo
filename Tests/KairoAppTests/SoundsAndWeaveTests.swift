import AppKit
import Foundation
import KairoCore
import Testing
@testable import KairoApp

/// v0.2.2 (Sunny): per-notification sounds at a lower volume, and a flight that snakes from A to B.
@Suite @MainActor struct SoundsAndWeaveTests {
    // MARK: Config

    @Test func soundsConfigReadsVolumeAndClips() throws {
        let json = #"{"sounds": {"volume": 0.35, "high": "~/x.wav", "normal": "Pop", "click": "none", "usage.alert": "Glass"}}"#
        let config = try JSONDecoder().decode(PetConfig.self, from: Data(json.utf8))
        #expect(config.sounds.volume == 0.35)
        #expect(config.sounds.clips == ["high": "~/x.wav", "normal": "Pop", "click": "none", "usage.alert": "Glass"])

        let loud = try JSONDecoder().decode(PetConfig.self, from: Data(#"{"sounds": {"volume": 7}}"#.utf8))
        #expect(loud.sounds.volume == 1)
        let none = try JSONDecoder().decode(PetConfig.self, from: Data("{}".utf8))
        #expect(none.sounds == SoundsConfig())
        // A broken "sounds" never breaks the rest of the config.
        let broken = try JSONDecoder().decode(PetConfig.self, from: Data(#"{"threshold": 80, "sounds": 3}"#.utf8))
        #expect(broken.threshold == 80 && broken.sounds == SoundsConfig())
    }

    // MARK: Player

    @Test func eventsPickTheirSoundByTypeThenPriority() throws {
        let file = try tinyWav()
        defer { try? FileManager.default.removeItem(at: file) }
        let player = makePlayer("pick")
        player.setSounds(volume: 0.35, clips: ["high": file.path, "normal": "Pop", "usage.alert": "Glass", "low": "none"])
        #expect(player.volume == 0.35)

        var now = Date(timeIntervalSince1970: 1_800_000_000)
        func next() -> Date { now = now.addingTimeInterval(10); return now }
        #expect(player.playEvent(type: "usage.alert", priority: "high", now: next()))
        #expect(player.lastClipKey == "usage.alert")
        #expect(player.playEvent(type: "notify", priority: "high", now: next()))
        #expect(player.lastClipKey == "high")
        #expect(player.playEvent(type: "notify", priority: "normal", now: next()))
        #expect(player.lastClipKey == "normal")
        #expect(!player.playEvent(type: "notify", priority: "low", now: next()))  // "none"
        // Cooldown folds a burst into one sound.
        #expect(player.playEvent(type: "notify", priority: "normal", now: next()))
        #expect(!player.playEvent(type: "notify", priority: "normal", now: now.addingTimeInterval(1)))
        // Mute silences every sound.
        player.isMuted = true
        #expect(!player.playEvent(type: "notify", priority: "high", now: next()))
    }

    @Test func withoutEntriesOnlyHighPriorityPlaysTheAlertSoundAsBefore() {
        let player = makePlayer("default")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(!player.playEvent(type: "notify", priority: "normal", now: now))
        #expect(!player.playEvent(type: "notify", priority: "low", now: now))
        #expect(player.playEvent(type: "notify", priority: "high", now: now))
        #expect(player.lastClipKey == "default")
    }

    @Test func clickUsesItsOwnSoundAndMissingFilesAreIgnored() throws {
        let file = try tinyWav()
        defer { try? FileManager.default.removeItem(at: file) }
        let player = makePlayer("click")
        player.setSounds(volume: 0.5, clips: ["click": file.path, "high": "/no/such/file.wav"])
        #expect(player.playClick())
        #expect(player.lastClipKey == "click")
        // The missing file is skipped, so high falls back to the alert sound.
        #expect(player.playEvent(type: "notify", priority: "high", now: Date()))
        #expect(player.lastClipKey == "default")
        player.setSounds(volume: 0.5, clips: ["click": "none"])
        #expect(!player.playClick())
        #expect(SoundPlayer.resolve("~/definitely-not-here.wav") == nil)
        #expect(SoundPlayer.resolve("Glass") != nil)
    }

    // MARK: Snake weave

    @Test func flightSnakesAcrossTheLineAndStillLandsExactly() {
        let plan = TravelPlan.make(from: .zero, to: CGPoint(x: 800, y: 0), reducedMotion: false)
        #expect(plan.weave > 10 && plan.weave <= TravelPlan.maxWeave)
        #expect(plan.weaveOffset(at: 0) == 0)
        #expect(abs(plan.weaveOffset(at: 1)) < 1e-9)
        #expect(plan.position(at: plan.duration) == plan.to)
        // It crosses the line: both sides are visited during the trip.
        let offsets = (1..<40).map { plan.weaveOffset(at: CGFloat($0) / 40) }
        #expect(offsets.contains { $0 > 3 } && offsets.contains { $0 < -3 })
        // Short hops do not weave.
        #expect(TravelPlan.make(from: .zero, to: CGPoint(x: 40, y: 0), reducedMotion: false).weave == 0)
        // Reduce Motion still jumps.
        #expect(TravelPlan.make(from: .zero, to: CGPoint(x: 800, y: 0), reducedMotion: true).duration == 0)
    }

    // MARK: Helpers

    private func makePlayer(_ suite: String) -> SoundPlayer {
        let name = "com.kairo.tests.sounds.\(suite)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return SoundPlayer(defaults: defaults)
    }

    /// A 0.05 s silent 16-bit mono WAV.
    private func tinyWav() throws -> URL {
        let samples = 2205, rate: UInt32 = 44_100
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + samples * 2)); d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(UInt32(samples * 2)); d.append(Data(count: samples * 2))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kairo-sound-\(UUID().uuidString).wav")
        try d.write(to: url)
        return url
    }
}
