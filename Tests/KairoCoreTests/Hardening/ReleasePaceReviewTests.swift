import Foundation
import Testing
@testable import KairoCore

@Suite struct ReleasePaceReviewTests {
    private let reset = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func fiveHourProjectionUsesPercentagePointDeficitAndRemainingAllowance() throws {
        let now = reset.addingTimeInterval(-3.75 * 3_600)
        let pace = try #require(PaceMath.pace(usedPercent: 50, windowMinutes: 300, resetsAt: reset, now: now))

        #expect(pace.kind == .deficit)
        #expect(pace.percent == 25)
        #expect(pace.runsOutAt == now.addingTimeInterval(75 * 60))
        #expect(pace.text == "25% in deficit · Runs out in 1h 15m")
    }

    @Test func weeklyProjectionShowsReserveIncludingExactlyEvenPace() throws {
        let now = reset.addingTimeInterval(-42 * 3_600)
        let reserve = try #require(PaceMath.pace(usedPercent: 50, windowMinutes: 10_080, resetsAt: reset, now: now))
        let even = try #require(PaceMath.pace(usedPercent: 75, windowMinutes: 10_080, resetsAt: reset, now: now))

        #expect(reserve.kind == .reserve && reserve.percent == 25)
        #expect(reserve.runsOutAt == nil)
        #expect(even.kind == .reserve && even.percent == 0)
        #expect(even.runsOutAt == nil)
    }

    @Test func startFloorAvoidsAZeroRateAndExhaustedWindowRunsOutNow() throws {
        let start = reset.addingTimeInterval(-300 * 60)
        let first = try #require(PaceMath.pace(usedPercent: 25, windowMinutes: 300, resetsAt: reset, now: start))
        let exhausted = try #require(PaceMath.pace(usedPercent: 100, windowMinutes: 300, resetsAt: reset, now: start))

        #expect(first.runsOutAt == start.addingTimeInterval(180))
        #expect(first.percent == 25)
        #expect(exhausted.runsOutAt == start)
        #expect(exhausted.text.hasSuffix("Runs out now"))
    }

    @Test func exactResetAndMissingInputsHaveNoPace() {
        let beforeReset = reset.addingTimeInterval(-3_600)
        #expect(PaceMath.pace(usedPercent: 10, windowMinutes: 300, resetsAt: reset, now: reset) == nil)
        #expect(PaceMath.pace(usedPercent: 10, windowMinutes: 0, resetsAt: reset, now: beforeReset) == nil)
        #expect(PaceMath.pace(usedPercent: nil, windowMinutes: 300, resetsAt: reset, now: beforeReset) == nil)
        #expect(PaceMath.pace(usedPercent: 10, windowMinutes: 300, resetsAt: nil, now: beforeReset) == nil)
        #expect(PaceMath.resetText(resetsAt: reset, now: reset) == "Resets now")
    }
}
