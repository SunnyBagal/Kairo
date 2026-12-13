// Owner: Bunny / UI lane (t2w). v0.2.3: the panel's Pomodoro tab. Set your own focus and break lengths, start and
// stop the timer, see today's focus by hour, and the log of finished (and stopped) focus blocks.
// Data: KairoCore's PomodoroTab (PomodoroTabBuilder); this file only renders it.
import Charts
import KairoCore
import SwiftUI

struct PomodoroPage: View {
    let model: UsagePanelModel
    let tab: PomodoroTab?

    private var accent: Color { Color(hex: PomodoroTab.accent) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            timerCard
            if let tab {
                VStack(alignment: .leading, spacing: 12) {
                    summary(tab)
                    if tab.running != nil || !tab.today.isEmpty {
                        FocusByHourChart(hours: tab.hourly, currentHour: tab.currentHour, accent: accent)
                    }
                    Divider()
                    log(tab)
                }
                .padding(12)
                .panelGroup()
            }
        }
    }

    // MARK: Timer

    @ViewBuilder private var timerCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let r = tab?.running, let ends = r.endsAt {
                runningCard(r, ends: ends)
            } else {
                setupCard
            }
        }
        .padding(12)
        .panelGroup()
    }

    private func runningCard(_ r: PomodoroStatus, ends: Date) -> some View {
        let isWork = r.phase == PomodoroState.Phase.work.rawValue
        let total = Double(((isWork ? r.workMinutes : r.breakMinutes) ?? 25) * 60)
        return TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let left = max(0, ends.timeIntervalSince(ctx.date))
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Label(isWork ? "Focus" : "Break", systemImage: isWork ? "brain.head.profile" : "cup.and.saucer")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isWork ? accent : Color.secondary)
                    Spacer()
                    Text("#\((r.completedWork ?? 0) + (isWork ? 1 : 0)) · ends \(UsageFormat.hhmm(ends))")
                        .font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                }
                Text(Self.clock(left))
                    .font(.system(size: 30, weight: .semibold, design: .rounded).monospacedDigit())
                    .accessibilityLabel("\(Int(left / 60)) minutes \(Int(left) % 60) seconds left")
                ProgressView(value: total > 0 ? min(1, max(0, 1 - left / total)) : 0)
                    .progressViewStyle(.linear)
                    .tint(isWork ? accent : Color.secondary)
                HStack {
                    Text("\(r.workMinutes ?? 0) min focus · \(r.breakMinutes ?? 0) min break")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                    Spacer()
                    Button(role: .destructive) { model.onPomodoroStop?() } label: {
                        Label("Stop", systemImage: "stop.fill").font(.system(size: 11, weight: .medium))
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    @ViewBuilder private var setupCard: some View {
        @Bindable var model = model
        HStack {
            Text("Pomodoro").font(.system(size: 17, weight: .semibold))
            Spacer()
            ForEach(Self.presets, id: \.0) { w, b in
                let on = model.pomodoroWork == w && model.pomodoroBreak == b
                Button("\(w)/\(b)") { model.pomodoroWork = w; model.pomodoroBreak = b }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: on ? .semibold : .regular).monospacedDigit())
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(on ? accent.opacity(0.18) : Color.primary.opacity(0.06)))
                    .foregroundStyle(on ? accent : Color.primary)
                    .help("\(w) min focus, \(b) min break")
            }
        }
        Stepper(value: $model.pomodoroWork, in: Pomodoro.workRange, step: 5) {
            minutesRow("Focus", model.pomodoroWork)
        }
        Stepper(value: $model.pomodoroBreak, in: Pomodoro.breakRange) {
            minutesRow("Break", model.pomodoroBreak)
        }
        Button {
            model.onPomodoroStart?(model.pomodoroWork, model.pomodoroBreak)
        } label: {
            Label("Start focus", systemImage: "play.fill")
                .font(.system(size: 12, weight: .semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(accent)
        .controlSize(.regular)
    }

    private func minutesRow(_ title: String, _ minutes: Int) -> some View {
        HStack {
            Text(title).font(.system(size: 11))
            Spacer()
            Text("\(minutes) min").font(.system(size: 11, weight: .medium).monospacedDigit())
        }
    }

    // MARK: Today

    private func summary(_ tab: PomodoroTab) -> some View {
        HStack(spacing: 12) {
            stat("\(tab.todayCount)", tab.todayCount == 1 ? "Pomodoro today" : "Pomodoros today")
            stat(Self.duration(tab.todayFocusedMinutes), "Focused today")
        }
    }

    private func stat(_ value: String, _ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(caption).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 17, weight: .semibold).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Log

    private func log(_ tab: PomodoroTab) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Today's log").font(.system(size: 11, weight: .semibold))
            if tab.today.isEmpty {
                Text(tab.running == nil ? "No sessions yet today." : "Your current session will appear here when it ends.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            ForEach(tab.today) { row in
                HStack(spacing: 8) {
                    Image(systemName: row.completed ? "checkmark.circle.fill" : "stop.circle")
                        .font(.system(size: 10))
                        .foregroundStyle(row.completed ? accent : Color.secondary)
                        .accessibilityLabel(row.completed ? "Completed" : "Stopped early")
                    Text(row.timeText).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text(row.completed ? "\(row.minutes) min" : "stopped · \(row.minutes) of \(row.plannedMinutes) min")
                        .font(.system(size: 10).monospacedDigit())
                }
            }
            if !tab.earlier.isEmpty {
                Text("Earlier this week").font(.system(size: 11, weight: .semibold)).padding(.top, 6)
                ForEach(tab.earlier) { day in
                    HStack {
                        Text(day.label).font(.system(size: 10)).foregroundStyle(.secondary)
                        Spacer()
                        Text("\(day.count) · \(Self.duration(day.minutes))").font(.system(size: 10).monospacedDigit())
                    }
                    .help("\(day.count) completed, \(Self.duration(day.minutes)) focused")
                }
            }
        }
    }

    // MARK: Format

    static let presets: [(Int, Int)] = [(25, 5), (50, 10), (90, 15)]

    /// "24:59", or "1:29:59" from an hour up (focus can be set up to 180 min).
    static func clock(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds).rounded(.up))
        if s >= 3_600 { return String(format: "%d:%02d:%02d", s / 3_600, s % 3_600 / 60, s % 60) }
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    static func duration(_ minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }
}

/// Today's focus, one bar per hour (midnight to midnight). Single series: the title names it, no legend.
/// Hover a bar for "09:00–10:00 · 35 min".
struct FocusByHourChart: View {
    let hours: [PomodoroHour]
    let currentHour: Int
    let accent: Color
    @State private var hovered: Int?

    /// One category per hour ("00" ... "23"), so bars have a real band width.
    static func key(_ h: Int) -> String { String(format: "%02d", h) }
    static let labelled: Set<String> = ["00", "06", "12", "18"]

    var body: some View {
        let maxV = hours.map(\.minutes).max() ?? 0
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                if let h = hovered, let p = hours.first(where: { $0.hour == h }) {
                    Text(p.label)
                    Text("·").foregroundStyle(.tertiary)
                    Text("\(Int(p.minutes.rounded())) min focused")
                } else {
                    Text("Focus by hour, today").foregroundStyle(.secondary)
                }
                Spacer()
                Text(maxV > 0 ? "max \(Int(maxV.rounded())) min" : "").foregroundStyle(.secondary)
            }
            .font(.system(size: 10).monospacedDigit())

            Chart(hours) { p in
                BarMark(x: .value("Hour", Self.key(p.hour)), y: .value("Minutes", p.minutes), width: .ratio(0.7))
                    .foregroundStyle(accent.opacity(hovered == nil || hovered == p.hour ? 1 : 0.45))
                    .cornerRadius(1.5)
            }
            .chartXScale(domain: (0..<24).map(Self.key))
            .chartYScale(domain: 0...max(maxV, 60))
            .chartXAxis {
                // Labels every 6 hours, and one tick under the current hour ("now").
                AxisMarks { v in
                    let key = v.as(String.self) ?? ""
                    if Self.labelled.contains(key) {
                        AxisValueLabel().font(.system(size: 8))
                    }
                    if key == Self.key(currentHour) {
                        AxisTick(length: 4, stroke: StrokeStyle(lineWidth: 2)).foregroundStyle(accent.opacity(0.7))
                    }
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
                                if let v: String = proxy.value(atX: x), let h = Int(v) {
                                    hovered = (0...23).contains(h) ? h : nil
                                }
                            case .ended:
                                hovered = nil
                            }
                        }
                }
            }
            .frame(height: 70)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Focus by hour today")
            .accessibilityValue(hours.filter { $0.minutes >= 1 }
                .map { "\($0.label): \(Int($0.minutes.rounded())) minutes" }.joined(separator: ", "))
        }
    }
}
