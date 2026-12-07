import Foundation

/// CONTRACTS v1.8 section 14.2: pace of one quota window, and its reset text.
///
/// Window length L = windowMinutes; start = resetsAt - L; elapsed = clamp((now - start) / L, 0, 1); used = usedPercent / 100.
/// - deficit when used > elapsed: N = round((used - elapsed) * 100). At the current rate (used / max(elapsed seconds, 60 s))
///   the window runs out at now + (1 - used) / rate. If that is before resetsAt: "N% in deficit · Runs out in <time>",
///   else "N% in deficit · Lasts until reset".
/// - reserve otherwise: N = round((elapsed - used) * 100), "N% in reserve · Lasts until reset".
/// - No pace (nil) without resetsAt or windowMinutes, or when now >= resetsAt (the reset text says "Resets now").
public struct Pace: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case deficit, reserve }
    public var kind: Kind
    /// Percentage points ahead of (deficit) or behind (reserve) an even pace. 0...100.
    public var percent: Int
    /// When the window runs out at the current rate, if that is before the reset. Deficit only.
    public var runsOutAt: Date?
    /// "12% in deficit · Runs out in 1h 20m", "30% in reserve · Lasts until reset".
    public var text: String
}

public enum PaceMath {
    /// Minimum elapsed time used for the rate, so a window that just started does not project "runs out in 0m".
    public static let minimumElapsed: TimeInterval = 60

    public static func pace(usedPercent: Double?, windowMinutes: Int?, resetsAt: Date?, now: Date) -> Pace? {
        guard let usedPercent, let windowMinutes, windowMinutes > 0, let resetsAt, now < resetsAt else { return nil }
        let length = TimeInterval(windowMinutes) * 60
        let start = resetsAt.addingTimeInterval(-length)
        let elapsedSeconds = min(max(now.timeIntervalSince(start), 0), length)
        let elapsed = elapsedSeconds / length
        let used = min(max(usedPercent / 100, 0), 1)
        if used > elapsed {
            let n = Int(((used - elapsed) * 100).rounded())
            let rate = used / max(elapsedSeconds, minimumElapsed)  // fraction per second
            let runsOut = now.addingTimeInterval((1 - used) / rate)
            if used >= 1 {
                return Pace(kind: .deficit, percent: n, runsOutAt: now, text: "\(n)% in deficit · Runs out now")
            }
            if runsOut < resetsAt {
                return Pace(kind: .deficit, percent: n, runsOutAt: runsOut,
                            text: "\(n)% in deficit · Runs out in \(duration(runsOut.timeIntervalSince(now)))")
            }
            return Pace(kind: .deficit, percent: n, runsOutAt: nil, text: "\(n)% in deficit · Lasts until reset")
        }
        let n = Int(((elapsed - used) * 100).rounded())
        return Pace(kind: .reserve, percent: n, runsOutAt: nil, text: "\(n)% in reserve · Lasts until reset")
    }

    /// "Resets in 4h 50m", "Resets in 12m", "Resets in 2d 3h", "Resets now" (at or after the reset). Floored to minutes.
    public static func resetText(resetsAt: Date?, now: Date) -> String? {
        guard let resetsAt else { return nil }
        let s = resetsAt.timeIntervalSince(now)
        if s < 60 { return "Resets now" }
        return "Resets in \(duration(s))"
    }

    /// Floored: "2d 3h", "4h 50m", "12m", "0m".
    public static func duration(_ seconds: TimeInterval) -> String {
        let m = Int(max(seconds, 0) / 60), h = m / 60, d = h / 24
        if d > 0 { return "\(d)d \(h % 24)h" }
        if h > 0 { return "\(h)h \(m % 60)m" }
        return "\(m)m"
    }

    /// "just now" under a minute, "Updated 3 min ago", "Updated 2 h ago", "Updated 3 d ago".
    public static func updatedText(_ fetchedAt: Date?, now: Date) -> String? {
        guard let fetchedAt else { return nil }
        let s = now.timeIntervalSince(fetchedAt)
        if s < 60 { return "Updated just now" }
        let m = Int(s / 60)
        if m < 60 { return "Updated \(m) min ago" }
        if m < 1440 { return "Updated \(m / 60) h ago" }
        return "Updated \(m / 1440) d ago"
    }
}
