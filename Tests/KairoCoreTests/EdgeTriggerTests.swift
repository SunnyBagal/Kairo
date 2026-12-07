import Foundation
import Testing
@testable import KairoCore

// Written by Artu 1 at Sunny's request (Phase 2 decision 1). Codex owns Tests/ and may move or extend this.
// Windows without resetsAt: alert on a fresh crossing to >= threshold, re-arm only below threshold - 10.

@Suite(.serialized) struct EdgeTriggerTests {
    let t0 = ISO8601.parse("2026-12-07T15:35:00Z")!
    let cfg = PetConfig(labels: ["work@example.com": "Work"])

    func reading(_ pct: Double, at: Date, fresh: Bool = true) -> FetchResult {
        let a = RawAccount(provider: "grok", accountId: "work@example.com", email: "work@example.com",
                           windows: [.init(kind: "weekly", usedPercent: pct, resetsAt: nil)],
                           billingDetail: nil, updatedAt: fresh ? at : at.addingTimeInterval(-7200))
        return FetchResult(provider: "grok", accounts: [a], errors: [], fetchedAt: at)
    }

    /// Feeds percentages one refresh at a time; returns how many alerts each refresh produced.
    func feed(_ pcts: [Double], from start: PetState = PetState()) -> ([Int], PetState) {
        var state = start
        var counts: [Int] = []
        for (i, p) in pcts.enumerated() {
            let at = t0.addingTimeInterval(Double(i) * 300)
            let out = UsageEngine.run(previous: state, results: [reading(p, at: at)], config: cfg, now: at)
            state = out.state
            counts.append(out.crossings.count)
        }
        return (counts, state)
    }

    @Test func from89To94Alerts() {
        let (counts, _) = feed([89, 94])
        #expect(counts == [0, 1])
    }

    @Test func from94To96IsSilent() {
        let (counts, _) = feed([94, 96])
        #expect(counts == [1, 0])
    }

    @Test func from96To70To91AlertsAgain() {
        let (counts, _) = feed([96, 70, 91])
        #expect(counts == [1, 0, 1])
    }

    @Test func dipInsideHysteresisDoesNotRearm() {
        // 85 is below 90 but not below 80: still disarmed.
        let (counts, _) = feed([94, 85, 93, 79, 92])
        #expect(counts == [1, 0, 0, 0, 1])
    }

    @Test func rearmBoundaryIsStrictAndRelativeToConfiguredThreshold() {
        let cfg = PetConfig(threshold: 75)
        let samples = [75.0, 65, 75, 64.99, 74.99, 75]
        var state = PetState()
        var counts: [Int] = []
        for (index, percent) in samples.enumerated() {
            let at = t0.addingTimeInterval(Double(index) * 300)
            let result = UsageEngine.run(previous: state, results: [reading(percent, at: at)], config: cfg, now: at)
            state = result.state
            counts.append(result.crossings.count)
        }
        #expect(counts == [1, 0, 0, 0, 0, 1])
    }

    @Test(arguments: [100, 1_000, 300_000])
    @MainActor func rearmedAlertIsDeliveredBeforeOriginalEventTTLExpires(stepMilliseconds: Int) {
        let started = t0
        let bus = EventBus(clock: { started })
        var delivered: [String] = []
        bus.subscribe { message in
            if case let .event(event) = message { delivered.append(event.body) }
        }

        var state = PetState()
        var engineEvents: [PetEvent] = []
        for (index, percent) in [96.0, 70, 91].enumerated() {
            let at = started.addingTimeInterval(Double(index * stepMilliseconds) / 1_000)
            let result = UsageEngine.run(previous: state, results: [reading(percent, at: at)], config: cfg, now: at)
            state = result.state
            if let event = result.alertEvent {
                engineEvents.append(event)
                bus.post(event)
            }
        }

        let expected = [
            "Grok Work has used 96% of its weekly limit",
            "Grok Work has used 91% of its weekly limit",
        ]
        #expect(engineEvents.map(\.body) == expected)
        #expect(engineEvents.allSatisfy { $0.anim == .roar })
        #expect(delivered == expected)
    }

    @Test func staleLowReadingDoesNotRearm() {
        var (_, state) = feed([94])
        let at = t0.addingTimeInterval(600)
        state = UsageEngine.run(previous: state, results: [reading(10, at: at, fresh: false)], config: cfg, now: at).state
        let later = at.addingTimeInterval(300)
        #expect(UsageEngine.run(previous: state, results: [reading(95, at: later)], config: cfg, now: later).crossings.isEmpty)
    }

    @Test func restartInBetweenDoesNotRepeat() throws {
        let dir = URL(fileURLWithPath: "/tmp").appendingPathComponent("apt-edge-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = StateStore(url: dir.appendingPathComponent("state.json"))
        let (first, s1) = feed([89, 94])
        try store.save(s1)
        // New process: state comes back from disk. Still above threshold: silent.
        let (second, s2) = feed([95, 97], from: StateStore(url: dir.appendingPathComponent("state.json")).load())
        #expect(first == [0, 1] && second == [0, 0])
        // Re-armed after a restart too.
        try store.save(feed([60], from: s2).1)
        #expect(feed([92], from: store.load()).0 == [1])
    }
}

// Artu 1, Codex identity follow-up: an org-only source reconciles with the email-backed account.
@Suite struct IdentityAliasTests {
    let now = ISO8601.parse("2026-12-07T15:35:00Z")!

    func entry(email: String?, org: String, pct: Double) -> Data {
        let e = email.map { #""accountEmail":"\#($0)","# } ?? ""
        return Data(#"[{"provider":"grok","usage":{\#(e)"accountOrganization":"\#(org)","updatedAt":"2026-12-07T15:34:00Z","primary":{"usedPercent":\#(pct),"windowMinutes":10080,"resetsAt":"2026-12-10T12:44:00Z"}}}]"#.utf8)
    }

    func result(_ d: Data) -> FetchResult {
        FetchResult(provider: "grok", accounts: CodexBarParser.parse(d, provider: "grok", allAccountsRun: false).accounts, errors: [], fetchedAt: now)
    }

    @Test func orgOnlySourceMergesWithEmailSourceSameRefresh() {
        let out = UsageEngine.run(previous: PetState(), results: [result(entry(email: "work@example.com", org: "org-1", pct: 93)),
                                                                  result(entry(email: nil, org: "org-1", pct: 95))],
                                  config: PetConfig(), now: now)
        #expect(Set(out.readings.map(\.accountId)) == ["work@example.com"])
        #expect(out.crossings.count == 1)
    }

    @Test func aliasPersistsAcrossRefreshes() {
        let first = UsageEngine.run(previous: PetState(), results: [result(entry(email: "work@example.com", org: "org-1", pct: 93))],
                                    config: PetConfig(), now: now)
        let second = UsageEngine.run(previous: first.state, results: [result(entry(email: nil, org: "org-1", pct: 95))],
                                     config: PetConfig(), now: now)
        #expect(second.readings.map(\.accountId) == ["work@example.com"])
        #expect(second.crossings.isEmpty)  // same account, same key: already fired
    }
}
