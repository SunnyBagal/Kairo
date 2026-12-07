// Owner: Bunny / UI lane (t2w). 7-day per-day bar chart (Swift Charts), Tokens or Cost.
// Built from measurements in docs/codexbar-ui-notes.md (bar width ratio 0.7, brand RGB); no CodexBar code.
import Charts
import SwiftUI

enum ChartMetric: String, CaseIterable, Identifiable {
    case tokens, cost
    var id: String { rawValue }
    var title: String { self == .tokens ? "Tokens" : "Cost" }

    static let defaultsKey = "AgentPet.chartMetric"
    static func load(_ d: UserDefaults = .standard) -> ChartMetric {
        d.string(forKey: defaultsKey).flatMap(ChartMetric.init(rawValue:)) ?? .tokens
    }
    func save(_ d: UserDefaults = .standard) { d.set(rawValue, forKey: Self.defaultsKey) }
}

struct ChartDay: Identifiable, Equatable {
    var id: String { key }
    let key: String      // YYYY-MM-DD
    let date: Date       // local start of day
    let tokens: Int
    let cost: Double?

    func value(_ m: ChartMetric) -> Double { m == .tokens ? Double(tokens) : (cost ?? 0) }

    /// Used tokens but CodexBar could not price them (e.g. an Antigravity model with no list price).
    /// In Cost mode such a day shows "tokens only", never a $0 bar.
    var isTokensOnly: Bool { cost == nil && tokens > 0 }
}

enum ChartData {
    static func dayFormatter() -> DateFormatter {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }

    /// The 7 local days ending today, filled from the series; missing days are 0 tokens / nil cost.
    static func lastSevenDays(_ series: PetCostSeries, today: Date = Date()) -> [ChartDay] {
        let f = dayFormatter()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        var byKey: [String: PetDailyUsage] = [:]
        for d in series.days { byKey[d.date] = d }
        let end = cal.startOfDay(for: today)
        return (0..<7).reversed().compactMap { back -> ChartDay? in
            guard let date = cal.date(byAdding: .day, value: -back, to: end) else { return nil }
            let key = f.string(from: date)
            let u = byKey[key]
            return ChartDay(key: key, date: date, tokens: max(u?.totalTokens ?? 0, 0),
                            cost: u?.costUSD.map { max($0, 0) })
        }
    }

    static func hasCost(_ days: [ChartDay]) -> Bool { days.contains { $0.cost != nil } }

    static func format(_ v: Double, _ m: ChartMetric) -> String {
        switch m {
        case .cost:
            return v >= 100 ? String(format: "$%.0f", v) : String(format: "$%.2f", v)
        case .tokens:
            let a = abs(v)
            if a >= 1_000_000_000 { return String(format: "%.1fB", v / 1_000_000_000) }
            if a >= 1_000_000 { return String(format: "%.1fM", v / 1_000_000) }
            if a >= 1_000 { return String(format: "%.0fK", v / 1_000) }
            return String(format: "%.0f", v)
        }
    }

    static func brandColor(_ provider: String) -> Color {
        switch provider {
        case "claude": Color(red: 204 / 255, green: 124 / 255, blue: 94 / 255)
        case "codex": Color(red: 73 / 255, green: 163 / 255, blue: 176 / 255)
        case "grok": Color(red: 16 / 255, green: 163 / 255, blue: 127 / 255)
        case "cursor": Color(red: 245 / 255, green: 78 / 255, blue: 0)
        // Not a brand colour: a neutral indigo of our own.
        case "antigravity": Color(red: 0.42, green: 0.45, blue: 0.86)
        default: Color.accentColor
        }
    }
}

/// One chart for one series. `title` is shown when the chart is a group chart.
struct DailyChartView: View {
    let series: PetCostSeries
    let metric: ChartMetric
    var title: String?
    @State private var hovered: ChartDay?

    private var days: [ChartDay] { ChartData.lastSevenDays(series) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title {
                Text(title).font(.system(size: 11, weight: .semibold))
            }
            content
        }
    }

    @ViewBuilder private var content: some View {
        switch series.state {
        case .noHistory:
            note("No history", detail: "This provider keeps no local usage log.")
        case .error where series.days.isEmpty:
            note("History unavailable", detail: series.errorMessage, isError: true)
        default:
            let d = days
            if metric == .cost && !ChartData.hasCost(d) {
                note("No cost data for these days", detail: "Switch to Tokens to see usage.")
            } else {
                caption(d)
                chart(d)
                if series.state == .error, let e = series.errorMessage {
                    Text("Last good history. \(e)")
                        .font(.system(size: 9)).foregroundStyle(.orange).lineLimit(1).help(e)
                }
            }
        }
    }

    private func caption(_ d: [ChartDay]) -> some View {
        HStack(spacing: 4) {
            if let h = hovered {
                Text(h.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                    .foregroundStyle(.primary)
                Text("·").foregroundStyle(.tertiary)
                Text(metric == .cost && h.isTokensOnly ? "tokens only, \(ChartData.format(Double(h.tokens), .tokens)) tokens"
                     : metric == .cost && h.cost == nil ? "no usage"
                     : ChartData.format(h.value(metric), metric) + (metric == .tokens ? " tokens" : ""))
                    .foregroundStyle(.primary)
            } else {
                Text("Last 7 days").foregroundStyle(.secondary)
                Text("·").foregroundStyle(.tertiary)
                Text(ChartData.format(d.reduce(0) { $0 + $1.value(metric) }, metric) + (metric == .tokens ? " tokens" : ""))
                    .foregroundStyle(.secondary)
                let tokensOnly = d.filter(\.isTokensOnly).count
                if metric == .cost && tokensOnly > 0 {
                    Text("· \(tokensOnly) \(tokensOnly == 1 ? "day" : "days") tokens only").foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 10).monospacedDigit())
    }

    private func chart(_ d: [ChartDay]) -> some View {
        let color = ChartData.brandColor(series.provider)
        let maxV = d.map { $0.value(metric) }.max() ?? 0
        return Chart(d) { day in
            if metric == .cost && day.isTokensOnly {
                // No $0 bar: a zero-height mark that only carries the "tokens only" label.
                BarMark(x: .value("Day", day.date, unit: .day), y: .value(metric.title, 0), width: .ratio(0.7))
                    .foregroundStyle(.clear)
                    .annotation(position: .top, alignment: .center, spacing: 2) {
                        Text("tokens\nonly")
                            .font(.system(size: 7, weight: .medium))
                            .multilineTextAlignment(.center)
                            .foregroundStyle(color.opacity(hovered == nil || hovered?.key == day.key ? 0.9 : 0.45))
                    }
            } else {
                BarMark(x: .value("Day", day.date, unit: .day), y: .value(metric.title, day.value(metric)), width: .ratio(0.7))
                    .foregroundStyle(color.opacity(hovered == nil || hovered?.key == day.key ? 1 : 0.45))
                    .cornerRadius(2)
            }
        }
        .chartYScale(domain: 0...max(maxV, metric == .cost ? 0.01 : 1))
        // The domain must end after the last day, or the last day's axis label is clipped.
        .chartXScale(domain: (d.first?.date ?? Date())...(Calendar.current.date(byAdding: .day, value: 1, to: d.last?.date ?? Date()) ?? Date()))
        .chartXAxis {
            // Labels at midday under each bar; `centered: true` drops the last day's label.
            AxisMarks(values: d.map { $0.date.addingTimeInterval(12 * 3600) }) { _ in
                AxisValueLabel(format: .dateTime.weekday(.narrow), anchor: .top)
                    .font(.system(size: 8))
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: [maxV]) { v in
                AxisValueLabel {
                    if let x = v.as(Double.self) { Text(ChartData.format(x, metric)).font(.system(size: 8)) }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let p):
                            guard let plot = proxy.plotFrame else { hovered = nil; return }
                            let x = p.x - geo[plot].origin.x
                            if let date: Date = proxy.value(atX: x) {
                                let cal = Calendar.current
                                hovered = d.first { cal.isDate($0.date, inSameDayAs: date) }
                            }
                        case .ended:
                            hovered = nil
                        }
                    }
            }
        }
        .frame(height: 64)
        .accessibilityLabel("\(series.label), last 7 days, \(metric.title)")
    }

    private func note(_ text: String, detail: String?, isError: Bool = false) -> some View {
        HStack(spacing: 6) {
            Image(systemName: isError ? "exclamationmark.triangle" : "chart.bar.xaxis")
                .foregroundStyle(isError ? Color.orange : Color.secondary)
            Text(text).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .font(.system(size: 10))
        .padding(.vertical, 6).padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
        .help(detail ?? text)
    }
}
