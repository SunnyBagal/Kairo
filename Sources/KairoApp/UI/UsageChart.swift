// Owner: Bunny / UI lane (t2w). v0.2: 30-day per-day bar chart (Swift Charts) in the provider's accent colour.
// Built from measurements in docs/codexbar-ui-notes.md (bar width ratio 0.7); no CodexBar code.
import Charts
import KairoCore
import SwiftUI

enum ChartMetric: String, CaseIterable, Identifiable {
    case tokens, cost
    var id: String { rawValue }
    var title: String { self == .tokens ? "Tokens" : "Cost" }

    static let defaultsKey = "Kairo.chartMetric"
    static func load(_ d: UserDefaults = .standard) -> ChartMetric {
        d.string(forKey: defaultsKey).flatMap(ChartMetric.init(rawValue:)) ?? .tokens
    }
    func save(_ d: UserDefaults = .standard) { d.set(rawValue, forKey: Self.defaultsKey) }
}

enum ChartFormat {
    static let dayParser: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func date(_ key: String) -> Date? { dayParser.date(from: key) }

    static func value(_ p: DayPoint, _ m: ChartMetric) -> Double {
        m == .tokens ? Double(p.tokens) : (p.costUSD ?? 0)
    }

    /// Cost mode: a day with tokens but no price shows "tokens only", never a $0 bar.
    static func isTokensOnly(_ p: DayPoint) -> Bool { p.costUSD == nil && p.tokens > 0 && !p.missing }

    static func money(_ v: Double) -> String { v >= 100 ? String(format: "$%.0f", v) : String(format: "$%.2f", v) }

    static func tokens(_ v: Double) -> String {
        let a = abs(v)
        if a >= 1_000_000_000 { return String(format: "%.1fB", v / 1_000_000_000) }
        if a >= 1_000_000 { return String(format: "%.1fM", v / 1_000_000) }
        if a >= 1_000 { return String(format: "%.0fK", v / 1_000) }
        return String(format: "%.0f", v)
    }

    static func format(_ v: Double, _ m: ChartMetric) -> String { m == .cost ? money(v) : tokens(v) + " tokens" }
}

/// 30 bars, accent colour, max label top-right, hover caption "Tue 2 Dec · 1.2M tokens".
struct DailyBarChart: View {
    let days: [DayPoint]
    let metric: ChartMetric
    let accent: Color
    @State private var hovered: String?

    private var hasCost: Bool { days.contains { $0.costUSD != nil && !$0.missing } }

    var body: some View {
        let pts = days.compactMap { p in ChartFormat.date(p.date).map { (p, $0) } }
        let maxV = pts.map { ChartFormat.value($0.0, metric) }.max() ?? 0
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                if let h = hovered, let p = days.first(where: { $0.date == h }), let d = ChartFormat.date(h) {
                    Text(d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                    Text("·").foregroundStyle(.tertiary)
                    Text(caption(p))
                } else {
                    Text("Last 30 days").foregroundStyle(.secondary)
                }
                Spacer()
                Text(maxV > 0 ? "max " + ChartFormat.format(maxV, metric) : "")
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 10).monospacedDigit())

            if metric == .cost && !hasCost {
                Text("No cost data for these days (tokens only).")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 70, alignment: .center)
            } else {
                Chart(pts, id: \.0.date) { p, date in
                    if metric == .cost && ChartFormat.isTokensOnly(p) {
                        RuleMark(x: .value("Day", date, unit: .day), yStart: .value("v", 0), yEnd: .value("v", maxV * 0.06))
                            .foregroundStyle(accent.opacity(0.35))
                            .lineStyle(StrokeStyle(lineWidth: 2, dash: [2, 2]))
                    } else {
                        BarMark(x: .value("Day", date, unit: .day), y: .value(metric.title, ChartFormat.value(p, metric)),
                                width: .ratio(0.7))
                            .foregroundStyle(accent.opacity(p.missing ? 0.15 : (hovered == nil || hovered == p.date ? 1 : 0.45)))
                            .cornerRadius(1.5)
                    }
                }
                .chartYScale(domain: 0...max(maxV, metric == .cost ? 0.01 : 1))
                .chartXAxis {
                    // First and last day only (CodexBar does the same), anchored inward so nothing is clipped.
                    AxisMarks(values: [pts.first?.1, pts.last?.1].compactMap { $0 }) { v in
                        AxisValueLabel(format: .dateTime.day().month(.abbreviated),
                                       anchor: v.index == 0 ? .topLeading : .topTrailing)
                            .font(.system(size: 8))
                    }
                }
                .chartYAxis(.hidden)
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let loc):
                                    guard let plot = proxy.plotFrame else { return }
                                    let x = loc.x - geo[plot].origin.x
                                    if let d: Date = proxy.value(atX: x) {
                                        hovered = pts.first { Calendar.current.isDate($0.1, inSameDayAs: d) }?.0.date
                                    }
                                case .ended:
                                    hovered = nil
                                }
                            }
                    }
                }
                .frame(height: 76)
                .accessibilityLabel("Last 30 days, \(metric.title)")
            }
        }
    }

    private func caption(_ p: DayPoint) -> String {
        if p.missing { return "no history for this day" }
        if metric == .cost {
            if ChartFormat.isTokensOnly(p) { return "tokens only, " + ChartFormat.tokens(Double(p.tokens)) + " tokens" }
            return ChartFormat.money(p.costUSD ?? 0) + (p.pricing == .partial ? " (partial)" : "")
        }
        return ChartFormat.tokens(Double(p.tokens)) + " tokens"
    }
}
