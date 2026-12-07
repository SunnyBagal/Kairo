import AppKit
import Foundation
import PetCore
import Testing
@testable import PetApp

@Suite @MainActor struct Phase3IdleStateMachineTests {
    @Test func sleepOnIdleWakeOnInputAndAnAlertWakesWithoutTheWakeAnimation() {
        _ = NSApplication.shared
        let defaults = UserDefaults(suiteName: "com.agentpet.tests.idle")!
        defaults.removePersistentDomain(forName: "com.agentpet.tests.idle")
        let pet = PetController(defaults: defaults)
        pet.sound.isMuted = true
        defer {
            pet.idle.stop()
            pet.animator.stop()
        }

        var idleSeconds: TimeInterval = 0
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        pet.setIdleMinutes(1)
        pet.idle.secondsSinceInput = { idleSeconds }
        pet.idle.now = { now }

        pet.idle.check()
        #expect(!pet.idle.isAsleep)
        #expect(pet.animator.state == .idle)

        idleSeconds = 59
        pet.idle.check()
        #expect(!pet.idle.isAsleep)

        idleSeconds = 60
        pet.idle.check()
        #expect(pet.idle.isAsleep)
        #expect(pet.animator.isSleeping)
        #expect(pet.animator.state == .sleep)

        // Still inside the 15 s poll window means no new input.
        idleSeconds = 15
        pet.idle.check()
        #expect(pet.idle.isAsleep)
        #expect(pet.animator.state == .sleep)

        idleSeconds = 0
        pet.idle.check()
        #expect(!pet.idle.isAsleep)
        #expect(!pet.animator.isSleeping)
        #expect(pet.animator.state == .wake)

        idleSeconds = 120
        pet.idle.check()
        #expect(pet.idle.isAsleep)
        #expect(pet.animator.state == .sleep)

        pet.show(event: PetUIEvent(type: "usage.alert", source: "usage", title: "Codex is at 94%",
                                    anim: .alert, priority: .high))
        #expect(!pet.idle.isAsleep)
        #expect(!pet.animator.isSleeping)
        #expect(pet.animator.state == .alert)

        // The alert holds the pet awake for the grace period even if the user is still away.
        idleSeconds = 600
        pet.idle.check()
        #expect(!pet.idle.isAsleep)
        now = now.addingTimeInterval(IdleWatcher.eventGrace + 1)
        pet.idle.check()
        #expect(pet.idle.isAsleep)
        #expect(pet.animator.state == .sleep)
    }
}

@Suite struct ProviderCardTests {
    @Test func codexAntigravityAndGrokCardsKeepStaleAndErrorWindows() throws {
        let now = try #require(ISO8601.parse("2026-12-08T12:00:00Z"))
        let readings = [
            row("codex", account: "work@example.com", label: "Codex", kind: "5h", slot: "primary",
                percent: 17, freshness: .fresh, now: now),
            row("codex", account: "work@example.com", label: "Codex", kind: "weekly", slot: "secondary",
                percent: 96, freshness: .stale, message: "stale, open CodexBar", now: now),
            row("antigravity", account: "default", label: "Antigravity", kind: "5h-gemini", slot: "extra",
                percent: 10, freshness: .fresh, group: "Gemini", now: now),
            row("antigravity", account: "default", label: "Antigravity", kind: "5h-claude-gpt", slot: "extra",
                percent: 20, freshness: .fresh, group: "Claude/GPT", now: now),
            row("antigravity", account: "default", label: "Antigravity", kind: "weekly-gemini", slot: "extra",
                percent: 40, freshness: .stale, message: "stale, open CodexBar", group: "Gemini", now: now),
            row("antigravity", account: "default", label: "Antigravity", kind: "weekly-claude-gpt", slot: "extra",
                percent: nil, freshness: .error, message: "timed out after 20s", group: "Claude/GPT", now: now),
            row("grok", account: "work@example.com", label: "Grok", kind: "5h", slot: "primary",
                percent: nil, freshness: .error, message: "timed out after 20s", now: now),
            row("cursor", account: "work@example.com", label: "Cursor", kind: "5h", slot: "primary",
                percent: 50, freshness: .fresh, now: now),
        ]
        let bridged = try PetUIBridge.convert(readings, to: [PetUsageReading].self)
        let model = UsagePanelModel()
        model.update(enabledProviders: ["codex", "antigravity", "grok"])
        model.update(readings: bridged, threshold: 90, lastRefresh: now)

        #expect(model.sections.map(\.provider) == ["codex", "antigravity", "grok"])

        let codex = try #require(model.sections.first { $0.provider == "codex" }?.cards.first)
        #expect(codex.placeholder == nil)
        #expect(codex.freshness == .stale)
        #expect(codex.errorMessage == "stale, open CodexBar")
        #expect(codex.windows.map(\.title) == ["5-hour", "Weekly"])
        #expect(codex.windows.map(\.reading.freshness) == [.fresh, .stale])
        #expect(codex.windows.map(\.reading.usedPercent) == [17, 96])

        let anti = try #require(model.sections.first { $0.provider == "antigravity" }?.cards.first)
        #expect(anti.placeholder == nil)
        #expect(anti.freshness == .stale)
        #expect(anti.windows.map(\.title) == ["Gemini 5-hour", "Claude/GPT 5-hour", "Gemini Weekly", "Claude/GPT Weekly"])
        #expect(anti.windows.map(\.reading.freshness) == [.fresh, .fresh, .stale, .error])
        #expect(anti.windows.map(\.reading.usedPercent) == [10, 20, 40, nil])
        #expect(anti.windows.last?.reading.errorMessage == "timed out after 20s")

        let grok = try #require(model.sections.first { $0.provider == "grok" }?.cards.first)
        #expect(grok.placeholder == nil)
        #expect(grok.freshness == .error)
        #expect(grok.errorMessage == "timed out after 20s")
        #expect(grok.windows.map(\.title) == ["5-hour"])
        #expect(grok.windows.map(\.reading.freshness) == [.error])
        #expect(grok.windows.first?.reading.usedPercent == nil)
    }

    private func row(_ provider: String, account: String, label: String, kind: String, slot: String,
                     percent: Double?, freshness: UsageReading.Freshness, message: String? = nil,
                     group: String? = nil, now: Date) -> UsageReading {
        UsageReading(provider: provider, accountId: account, label: label, windowKind: kind,
                     usedPercent: percent, resetsAt: percent == nil ? nil : now.addingTimeInterval(3600),
                     fetchedAt: now, freshness: freshness, errorMessage: message, slot: slot, windowGroup: group)
    }
}
