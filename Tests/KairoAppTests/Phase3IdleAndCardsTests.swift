import AppKit
import Foundation
import KairoCore
import Testing
@testable import KairoApp

@Suite @MainActor struct Phase3IdleStateMachineTests {
    @Test func sleepsAfterIdleAndWakesOnInput() {
        _ = NSApplication.shared
        let defaults = UserDefaults(suiteName: "com.kairo.tests.idle")!
        defaults.removePersistentDomain(forName: "com.kairo.tests.idle")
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
        pet.animator.stop()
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
        pet.animator.stop()
        #expect(!pet.idle.isAsleep)
        #expect(!pet.animator.isSleeping)
        #expect(pet.animator.state == .wake)
    }

    @Test func alertWakesASleepingPetWithoutTheWakeAnimation() {
        let (pet, idleSeconds, now) = sleepingPet()
        defer { pet.idle.stop(); pet.animator.stop() }
        #expect(pet.idle.isAsleep)
        #expect(pet.animator.state == .sleep)

        pet.show(event: PetUIEvent(type: "usage.alert", source: "usage", title: "Codex is at 94%",
                                    anim: .alert, priority: .high))
        pet.animator.stop()
        #expect(!pet.idle.isAsleep)
        #expect(!pet.animator.isSleeping)
        // Every notification roars (Sunny, v0.2.2), whatever anim the event asked for.
        #expect(pet.animator.state == .roar)

        idleSeconds.wrappedValue = 600
        pet.idle.check()
        #expect(!pet.idle.isAsleep)
        #expect(pet.animator.state == .roar)

        now.wrappedValue = now.wrappedValue.addingTimeInterval(IdleWatcher.eventGrace + 1)
        pet.idle.check()
        pet.animator.stop()
        #expect(pet.idle.isAsleep)
        #expect(pet.animator.isSleeping)
        // The roar one-shot is not cut. Sleep starts when it finishes.
        #expect(pet.animator.state == .roar)
    }

    @Test func wakeAnimationFinishesThenThePetGoesBackToSleep() {
        let (pet, idleSeconds, _) = sleepingPet()
        defer { pet.idle.stop(); pet.animator.stop() }
        // Step frames exactly as the frame timer would, until the sleep frame is held.
        let reached1 = step(pet) { pet.animator.isHolding }
        #expect(reached1, "pet.animator.isHolding")
        #expect(pet.animator.currentFrame?.image === pet.animator.library.frames(for: .sleep).last?.image)

        // Input: wake plays once and runs to its end.
        idleSeconds.wrappedValue = 0
        pet.idle.check()
        #expect(pet.animator.state == .wake)
        let reached2 = step(pet) { pet.animator.state == .idle }
        #expect(reached2, "pet.animator.state == .idle")
        #expect(!pet.animator.isSleeping)

        // Away again: back to sleep, last sleep frame held, frame timer off.
        idleSeconds.wrappedValue = 60
        pet.idle.check()
        #expect(pet.idle.isAsleep)
        #expect(pet.animator.state == .sleep)
        let reached3 = step(pet) { pet.animator.isHolding }
        #expect(reached3, "pet.animator.isHolding")
        #expect(pet.animator.state == .sleep)
        #expect(!pet.animator.isTimerRunning)
    }

    @Test func sleepRequestedDuringWakeWaitsForTheWakeToFinish() {
        let (pet, idleSeconds, _) = sleepingPet()
        defer { pet.idle.stop(); pet.animator.stop() }
        idleSeconds.wrappedValue = 0
        pet.idle.check()
        #expect(pet.animator.state == .wake)
        // Away again before the wake has finished: the wake is not cut, then sleep follows and holds.
        idleSeconds.wrappedValue = 60
        pet.idle.check()
        #expect(pet.idle.isAsleep)
        #expect(pet.animator.state == .wake)
        let reached4 = step(pet) { pet.animator.state == .sleep }
        #expect(reached4, "pet.animator.state == .sleep")
        let reached5 = step(pet) { pet.animator.isHolding }
        #expect(reached5, "pet.animator.isHolding")
        #expect(!pet.animator.isTimerRunning)
    }

    /// Advances frames one by one (at most 64) until the condition holds. Takes an explicit closure and
    /// is called outside `#expect`: the macro evaluates sub-expressions eagerly, which would freeze an
    /// `@autoclosure` argument at its first value.
    private func step(_ pet: PetController, until ready: () -> Bool) -> Bool {
        for _ in 0..<64 {
            if ready() { return true }
            pet.animator.advanceFrame()
        }
        return ready()
    }

    private func sleepingPet() -> (PetController, Wrapped<TimeInterval>, Wrapped<Date>) {
        _ = NSApplication.shared
        let defaults = UserDefaults(suiteName: "com.kairo.tests.idle")!
        defaults.removePersistentDomain(forName: "com.kairo.tests.idle")
        let pet = PetController(defaults: defaults)
        pet.sound.isMuted = true
        let idleSeconds = Wrapped<TimeInterval>(0)
        let now = Wrapped(Date(timeIntervalSince1970: 1_800_000_000))
        pet.setIdleMinutes(1)
        pet.idle.secondsSinceInput = { idleSeconds.wrappedValue }
        pet.idle.now = { now.wrappedValue }
        idleSeconds.wrappedValue = 60
        pet.idle.check()
        pet.animator.stop()
        return (pet, idleSeconds, now)
    }
}

private final class Wrapped<T> {
    var wrappedValue: T
    init(_ value: T) { wrappedValue = value }
}

@Suite @MainActor struct ProviderCardTests {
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
        // v0.2: KairoCore's PanelBuilder is the presenter the panel renders.
        let model = PanelBuilder.build(readings: readings, history: [], enabled: ["codex", "antigravity", "grok"],
                                       calendar: nil, now: now)

        #expect(model.providers.map(\.provider) == ["codex", "antigravity", "grok"])

        let codex = try #require(model.providers.first { $0.provider == "codex" }?.accounts.first)
        #expect(!codex.notSetUp && !codex.noData)
        #expect(codex.freshness == .stale)
        #expect(codex.problem == "stale, open CodexBar")
        #expect(codex.windows.map(\.title) == ["5-hour", "Weekly"])
        #expect(codex.windows.map(\.freshness) == [.fresh, .stale])
        #expect(codex.windows.map(\.usedPercent) == [17, 96])

        let anti = try #require(model.providers.first { $0.provider == "antigravity" }?.accounts.first)
        #expect(!anti.notSetUp && !anti.noData)
        #expect(anti.freshness == .stale)
        // Exactly the data's order (5-hour rows were sent first, then weekly). No sorting in the check,
        // so a presenter that reorders same-duration windows (e.g. by percent) fails here.
        #expect(anti.windows.map(\.title) == ["Gemini 5-hour", "Claude/GPT 5-hour", "Gemini Weekly", "Claude/GPT Weekly"])
        #expect(anti.windows.map(\.usedPercent) == [10, 20, 40, nil])
        #expect(anti.windows.map(\.freshness) == [.fresh, .fresh, .stale, .error])
        let antiByTitle = Dictionary(uniqueKeysWithValues: anti.windows.map { ($0.title, $0) })
        #expect(antiByTitle["Gemini 5-hour"]?.freshness == .fresh)
        #expect(antiByTitle["Gemini 5-hour"]?.usedPercent == 10)
        #expect(antiByTitle["Claude/GPT 5-hour"]?.usedPercent == 20)
        #expect(antiByTitle["Gemini Weekly"]?.freshness == .stale)
        #expect(antiByTitle["Gemini Weekly"]?.errorMessage == "stale, open CodexBar")
        #expect(antiByTitle["Claude/GPT Weekly"]?.freshness == .error)
        #expect(antiByTitle["Claude/GPT Weekly"]?.usedPercent == nil)
        #expect(antiByTitle["Claude/GPT Weekly"]?.errorMessage == "timed out after 20s")

        let grok = try #require(model.providers.first { $0.provider == "grok" }?.accounts.first)
        #expect(!grok.notSetUp)
        #expect(grok.freshness == .error)
        #expect(grok.problem == "timed out after 20s")
        #expect(grok.windows.map(\.title) == ["5-hour"])
        #expect(grok.windows.map(\.freshness) == [.error])
        #expect(grok.windows.first?.usedPercent == nil)
    }

    private func row(_ provider: String, account: String, label: String, kind: String, slot: String,
                     percent: Double?, freshness: UsageReading.Freshness, message: String? = nil,
                     group: String? = nil, now: Date) -> UsageReading {
        UsageReading(provider: provider, accountId: account, label: label, windowKind: kind,
                     usedPercent: percent, resetsAt: percent == nil ? nil : now.addingTimeInterval(3600),
                     fetchedAt: now, freshness: freshness, errorMessage: message, slot: slot, windowGroup: group)
    }
}
