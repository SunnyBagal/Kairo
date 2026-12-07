// Owner: Bunny / UI lane (t2w). v0.2 panel, modelled on CodexBar's menu card (measurements in
// docs/codexbar-ui-notes.md; no CodexBar code). Tabs: Overview, one per enabled provider, Calendar.
// The data model is KairoCore's PanelModel (CONTRACTS v1.8 section 14); this file only renders it.
import AppKit
import KairoCore
import Observation
import SwiftUI

@MainActor
@Observable
final class UsagePanelModel {
    private(set) var readings: [UsageReading] = []
    private(set) var history: [CostSeries] = []
    private(set) var enabledProviders: [String]?
    var calendarTab: CalendarTab?
    var threshold: Double = 90
    var lastRefresh: Date?
    var isMuted = false
    var soundName = SoundPlayer.defaultSoundName
    /// Phase 3 top line on the Overview page.
    var nextEvent: PetCalendarUIEvent?
    var selectedTab = "overview" { didSet { if selectedTab != oldValue { onLayoutChange?() } } }
    /// Index into the Claude page's accounts (Personal, Work, ...).
    var accountIndex: [String: Int] = [:] { didSet { onLayoutChange?() } }
    /// Calendar: the day whose events are listed under the grid.
    var selectedDay: String? { didSet { if selectedDay != oldValue { onLayoutChange?() } } }
    /// Global Tokens | Cost toggle for every chart. Persisted.
    var metric: ChartMetric { didSet { if metric != oldValue { metric.save(defaults) } } }
    var recentExpanded = false { didSet { if recentExpanded != oldValue { onLayoutChange?() } } }
    private(set) var recent: [RecentEvent] = []
    static let recentLimit = 5
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored var onToggleMute: (() -> Void)?
    @ObservationIgnored var onRefresh: (() -> Void)?
    @ObservationIgnored var onSettings: (() -> Void)?
    @ObservationIgnored var onQuit: (() -> Void)?
    @ObservationIgnored var onSnapshot: (() -> Void)?
    @ObservationIgnored var onLayoutChange: (() -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        metric = ChartMetric.load(defaults)
    }

    func record(_ event: PetUIEvent, at date: Date = Date()) {
        recent.removeAll { $0.id == event.id }
        recent.insert(RecentEvent(id: event.id, at: date,
                                  sourceLabel: PetSourceLabel.label(source: event.source, type: event.type),
                                  title: event.title, priority: event.priority), at: 0)
        if recent.count > Self.recentLimit { recent.removeLast(recent.count - Self.recentLimit) }
    }

    func update(readings: [UsageReading], threshold: Double, lastRefresh: Date?) {
        if self.readings != readings { self.readings = readings }
        if self.threshold != threshold { self.threshold = threshold }
        if self.lastRefresh != lastRefresh { self.lastRefresh = lastRefresh }
    }

    func update(history: [CostSeries]) { if self.history != history { self.history = history } }
    func update(enabledProviders: [String]?) { if self.enabledProviders != enabledProviders { self.enabledProviders = enabledProviders } }

    /// The page model at `now`. Cheap; rebuilt by the visible view every 30 s, never while the panel is closed.
    func model(now: Date = Date()) -> PanelModel {
        PanelBuilder.build(readings: readings, history: history, enabled: enabledProviders, calendar: calendarTab, now: now)
    }

    func select(row: OverviewRow, in model: PanelModel) {
        selectedTab = row.tab
        if let page = model.providers.first(where: { $0.provider == row.tab }),
           let i = page.accounts.firstIndex(where: { $0.id == row.accountKey }) {
            accountIndex[row.tab] = i
        }
    }
}

enum UsageFormat {
    static func hhmm(_ date: Date?) -> String {
        guard let date else { return "--:--" }
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }

    static func percent(_ v: Double?) -> String {
        guard let v else { return "–" }
        return "\(Int(v.rounded(.down)))%"
    }

    /// Bar colour: amber from 75 % used, red from the alert threshold (default 90).
    static func level(_ used: Double?, threshold: Double) -> Color {
        guard let used else { return .secondary }
        if used >= threshold { return Color(red: 0.86, green: 0.18, blue: 0.16) }
        if used >= min(75, threshold) { return Color(red: 0.95, green: 0.62, blue: 0.07) }
        return Color(red: 0.2, green: 0.65, blue: 0.35)
    }
}

extension Color {
    /// "#RRGGBB".
    init(hex: String) {
        let v = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x8E8E93
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

// MARK: - Root

struct UsagePanelView: View {
    let model: UsagePanelModel
    /// Height for the scroll area; nil = natural height (measuring and snapshots).
    var scrollHeight: CGFloat?
    /// Fixed clock for snapshots and tests; nil = live (TimelineView, every 30 s, only while on screen).
    var fixedNow: Date?

    static let width: CGFloat = 380

    var body: some View {
        if let fixedNow {
            content(model.model(now: fixedNow))
        } else {
            TimelineView(.periodic(from: .now, by: 30)) { ctx in content(model.model(now: ctx.date)) }
        }
    }

    private func content(_ m: PanelModel) -> some View {
        VStack(spacing: 0) {
            TabBar(model: model, tabs: m.tabs)
            Divider().opacity(0.5)
            if let scrollHeight {
                ScrollView(.vertical) { PageView(model: model, panel: m) }
                    .frame(height: scrollHeight)
            } else {
                PageView(model: model, panel: m)
            }
            Divider().opacity(0.5)
            FooterBar(model: model)
        }
        .frame(width: Self.width)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct TabBar: View {
    let model: UsagePanelModel
    let tabs: [PanelTab]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(tabs) { tab in
                let selected = model.selectedTab == tab.id
                let accent = Color(hex: tab.accent)
                Button { model.selectedTab = tab.id } label: {
                    VStack(spacing: 3) {
                        ZStack {
                            Circle().fill(selected ? accent : Color.primary.opacity(0.08)).frame(width: 24, height: 24)
                            if let symbol = tab.symbol {
                                Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                            } else {
                                Text(tab.badge).font(.system(size: 10, weight: .bold, design: .rounded))
                            }
                        }
                        .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.75))
                        Text(tab.title).font(.system(size: 9, weight: selected ? .semibold : .regular)).lineLimit(1)
                            .foregroundStyle(selected ? accent : Color.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 7).fill(selected ? accent.opacity(0.12) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(tab.title)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
    }
}

struct PageView: View {
    let model: UsagePanelModel
    let panel: PanelModel

    var body: some View {
        Group {
            switch model.selectedTab {
            case "overview": OverviewPage(model: model, panel: panel)
            case "calendar": CalendarPage(model: model, tab: panel.calendar)
            default:
                if let page = panel.providers.first(where: { $0.provider == model.selectedTab }) {
                    ProviderPageView(model: model, page: page)
                } else {
                    OverviewPage(model: model, panel: panel)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct FooterBar: View {
    let model: UsagePanelModel

    var body: some View {
        HStack(spacing: 10) {
            Button { model.onRefresh?() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                .keyboardShortcut("r", modifiers: .command).help("Refresh now (⌘R)")
            Button { model.onSettings?() } label: { Label("Settings", systemImage: "gearshape") }
                .keyboardShortcut(",", modifiers: .command).help("Open config.json (⌘,)")
            Button { model.onSnapshot?() } label: { Label("Copy snapshot", systemImage: "camera") }
                .help("Copy this page as a PNG")
            Spacer()
            Button { model.onToggleMute?() } label: {
                Image(systemName: model.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
            }
            .help(model.isMuted ? "Alert sound is muted. Click to unmute." : "Mute alert sound (\(model.soundName))")
            .accessibilityLabel(model.isMuted ? "Unmute" : "Mute")
            Button { model.onQuit?() } label: { Label("Quit", systemImage: "power") }
                .keyboardShortcut("q", modifiers: .command).help("Quit Kairo (⌘Q)")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .font(.system(size: 12))
        .padding(.horizontal, 12).padding(.vertical, 7)
    }
}

// MARK: - Provider page

struct ProviderPageView: View {
    let model: UsagePanelModel
    let page: ProviderPage

    private var index: Int { min(model.accountIndex[page.provider] ?? 0, max(page.accounts.count - 1, 0)) }

    var body: some View {
        let accent = Color(hex: page.accent)
        let account = page.accounts.isEmpty ? nil : page.accounts[index]
        VStack(alignment: .leading, spacing: 12) {
            if let account { HeaderView(page: page, account: account) }
            if let e = page.errorMessage {
                Text(e).font(.system(size: 10)).foregroundStyle(.red).lineLimit(2).help(e)
            }
            if page.accounts.count > 1 {
                Picker("Account", selection: Binding(get: { index }, set: { model.accountIndex[page.provider] = $0 })) {
                    ForEach(Array(page.accounts.enumerated()), id: \.offset) { i, a in Text(a.label ?? a.displayName).tag(i) }
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small)
            }
            if let account {
                if account.notSetUp {
                    Text("Not set up, see docs/claude-two-accounts.md").font(.system(size: 11)).foregroundStyle(.secondary)
                } else if account.noData {
                    Text("No data yet").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                ForEach(account.windows) { w in WindowRowV2(line: w, threshold: model.threshold) }
                HistoryView(model: model, blocks: blocks(for: account), accent: accent)
            }
        }
    }

    private func blocks(for account: AccountPage) -> [HistoryBlock] {
        if let h = account.history { return [h] }
        return account.historyIsShared || page.accounts.count == 1 ? page.sharedHistory : []
    }
}

struct HeaderView: View {
    let page: ProviderPage
    let account: AccountPage

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(account.updated ?? (account.notSetUp ? "Not set up" : "No reading yet"))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Text([account.label ?? page.name, account.plan].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 12, weight: .semibold))
                    .help(account.labelAssumed ? "No label for this account in config.json; shown as Personal." : "")
            }
            if let p = account.problem {
                Text(p).font(.system(size: 10)).foregroundStyle(account.freshness == .error ? Color.red : Color.orange)
                    .lineLimit(2).help(p)
            }
        }
    }
}

struct WindowRowV2: View {
    let line: WindowLine
    let threshold: Double

    var body: some View {
        if line.isBilling {
            HStack {
                Text(line.title).font(.system(size: 12, weight: .medium))
                Spacer()
                Text(line.detail ?? "–").font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(line.title).font(.system(size: 12, weight: .medium))
                    Text(line.leftPercent.map { "\(Int($0.rounded(.down)))% left" } ?? "–")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(UsageFormat.level(line.usedPercent, threshold: threshold))
                    Spacer(minLength: 4)
                    if let r = line.resetText {
                        Text(r).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                ThickBar(used: line.usedPercent, color: UsageFormat.level(line.usedPercent, threshold: threshold))
                    .frame(height: 8)
                    .opacity(line.freshness == .fresh ? 1 : 0.5)
                if let pace = line.pace {
                    Text(pace.text)
                        .font(.system(size: 10))
                        .foregroundStyle(pace.kind == .deficit ? Color.orange : Color.secondary)
                } else if let e = line.errorMessage, line.freshness != .fresh {
                    Text(e).font(.system(size: 10)).foregroundStyle(.orange).lineLimit(1).help(e)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

struct ThickBar: View {
    let used: Double?
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule().fill(color).frame(width: geo.size.width * CGFloat(min(max((used ?? 0) / 100, 0), 1)))
            }
        }
    }
}

struct HistoryView: View {
    let model: UsagePanelModel
    let blocks: [HistoryBlock]
    let accent: Color

    var body: some View {
        if blocks.isEmpty {
            Text("No history yet").font(.system(size: 10)).foregroundStyle(.tertiary)
        }
        ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in
            VStack(alignment: .leading, spacing: 10) {
                if let t = b.title { Text(t).font(.system(size: 11, weight: .semibold)) }
                switch b.state {
                case .noHistory:
                    note("No history", detail: "This provider keeps no local usage log.")
                case .error where b.days.isEmpty:
                    note("History unavailable", detail: b.errorMessage, warn: true)
                default:
                    StatsGridView(stats: b.stats)
                    DailyBarChart(days: b.days, metric: model.metric, accent: accent)
                    if b.state == .error, let e = b.errorMessage {
                        Text("Last good history. \(e)").font(.system(size: 9)).foregroundStyle(.orange).lineLimit(1).help(e)
                    }
                    RecentWindowsView(windows: b.recentWindows)
                    if let top = b.topModel { TopModelView(top: top) }
                    @Bindable var model = model
                    Picker("Chart", selection: $model.metric) {
                        ForEach(ChartMetric.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().controlSize(.small)
                    .help("Every chart as tokens or cost")
                }
            }
        }
    }

    private func note(_ text: String, detail: String?, warn: Bool = false) -> some View {
        HStack(spacing: 6) {
            Image(systemName: warn ? "exclamationmark.triangle" : "chart.bar.xaxis")
                .foregroundStyle(warn ? Color.orange : Color.secondary)
            Text(text).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .font(.system(size: 11))
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.05)))
        .help(detail ?? text)
    }
}

/// 2 columns. Only the fields the data has (never a fake 0).
struct StatsGridView: View {
    let stats: StatsGrid

    var body: some View {
        let cells: [(String, String)] = [
            stats.todayCostUSD.map { ("Today", ChartFormat.money($0)) }
                ?? stats.todayTokens.flatMap { $0 > 0 ? ("Today", ChartFormat.tokens(Double($0)) + " tokens") : nil },
            stats.cost30dUSD.map { ("30 days", (stats.cost30dPartial ? "≥ " : "") + ChartFormat.money($0)) },
            stats.tokens30d.map { ("30d tokens", ChartFormat.tokens(Double($0))) },
            stats.requests30d.map { ("Requests", "\($0)") },
        ].compactMap { $0 }
        if !cells.isEmpty {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
                ForEach(cells, id: \.0) { title, value in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.system(size: 10)).foregroundStyle(.secondary)
                        Text(value).font(.system(size: 14, weight: .semibold).monospacedDigit())
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.05)))
                }
            }
        }
    }
}

struct RecentWindowsView: View {
    let windows: [RecentWindow]

    var body: some View {
        if !windows.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Recent windows").font(.system(size: 11, weight: .semibold))
                ForEach(windows) { w in
                    HStack(spacing: 6) {
                        Text(w.label).font(.system(size: 11))
                        if w.partial {
                            Text("partial estimate").font(.system(size: 9)).foregroundStyle(.orange)
                        }
                        Spacer()
                        Text([w.costUSD.map(ChartFormat.money), ChartFormat.tokens(Double(w.tokens)) + " tokens"]
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .help("\(w.startDate) to \(w.endDate)")
                }
            }
        }
    }
}

struct TopModelView: View {
    let top: TopModel

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Top model").font(.system(size: 11, weight: .semibold))
                Spacer()
                Text([top.name, top.costUSD.map(ChartFormat.money), top.share.map { "\(Int(($0 * 100).rounded()))%" }]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11).monospacedDigit()).lineLimit(1)
            }
            Text(top.footnote).font(.system(size: 9)).foregroundStyle(.tertiary)
        }
    }
}

// MARK: - Overview

struct OverviewPage: View {
    let model: UsagePanelModel
    let panel: PanelModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let e = model.nextEvent { NextEventLine(event: e) }
            if panel.overview.isEmpty {
                Text("No readings yet. Waiting for CodexBar…").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            ForEach(panel.overview) { row in
                Button { model.select(row: row, in: panel) } label: { OverviewRowView(row: row, threshold: model.threshold, panel: panel) }
                    .buttonStyle(.plain)
                    .help("Open \(row.label)")
            }
            RecentSection(model: model)
        }
    }
}

struct OverviewRowView: View {
    let row: OverviewRow
    let threshold: Double
    let panel: PanelModel

    var body: some View {
        let accent = Color(hex: panel.tabs.first { $0.id == row.tab }?.accent ?? "#8E8E93")
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Circle().fill(accent).frame(width: 7, height: 7)
                Text(row.label).font(.system(size: 12, weight: .semibold))
                if row.freshness == .stale { Text("stale").font(.system(size: 9)).foregroundStyle(.orange) }
                if row.freshness == .error { Text("error").font(.system(size: 9)).foregroundStyle(.red) }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(.tertiary)
            }
            if row.notSetUp {
                Text("Not set up").font(.system(size: 10)).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 10) {
                    mini("5-hour", row.fiveHourPercent)
                    mini("Weekly", row.weeklyPercent)
                }
                if let p = row.worstPace {
                    Text(p.text).font(.system(size: 9)).foregroundStyle(p.kind == .deficit ? Color.orange : Color.secondary)
                }
            }
        }
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
        .contentShape(Rectangle())
    }

    private func mini(_ title: String, _ used: Double?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).font(.system(size: 9)).foregroundStyle(.secondary)
                Spacer()
                Text(UsageFormat.percent(used)).font(.system(size: 9, weight: .semibold).monospacedDigit())
            }
            ThickBar(used: used, color: UsageFormat.level(used, threshold: threshold)).frame(height: 5)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Phase 3 line: "Interview with X in 42 min". Hidden past the 12 h horizon or once over.
struct NextEventLine: View {
    let event: PetCalendarUIEvent

    var body: some View {
        if let line = event.line(at: Date()) {
            HStack(spacing: 6) {
                Image(systemName: "calendar").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(line.when == "now" ? Color.orange : Color.secondary)
                Text(line.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
                Text(line.when).font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(line.when == "now" ? Color.orange : Color.secondary).fixedSize()
                Spacer(minLength: 0)
            }
        }
    }
}

struct RecentSection: View {
    let model: UsagePanelModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { model.recentExpanded.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: model.recentExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold)).frame(width: 10)
                    Text("Recent events").font(.system(size: 11, weight: .semibold))
                    Text("(\(model.recent.count))").font(.system(size: 10)).foregroundStyle(.tertiary)
                    Spacer()
                }
                .foregroundStyle(.secondary).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if model.recentExpanded {
                ForEach(model.recent) { e in
                    HStack(spacing: 8) {
                        Text(UsageFormat.hhmm(e.at)).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                        SourceTag(label: e.sourceLabel)
                        Text(e.title).font(.system(size: 11)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 14)
                }
                if model.recent.isEmpty {
                    Text("No events yet").font(.system(size: 11)).foregroundStyle(.tertiary).padding(.leading, 14)
                }
            }
        }
        .padding(.top, 4)
    }
}

// MARK: - Calendar

struct CalendarPage: View {
    let model: UsagePanelModel
    let tab: CalendarTab?

    var body: some View {
        if let tab, tab.state == .ok, let month = tab.month {
            VStack(alignment: .leading, spacing: 10) {
                Text(month.title).font(.system(size: 13, weight: .semibold))
                MonthGridView(model: model, month: month)
                if let sel = model.selectedDay, let day = month.weeks.flatMap({ $0 }).compactMap({ $0 }).first(where: { $0.date == sel }) {
                    list(title: "\(day.day) \(month.title.split(separator: " ").first ?? "")", items: day.items,
                         empty: "No events on this day.")
                }
                list(title: "Today", items: tab.today, empty: "Nothing today.")
                VStack(alignment: .leading, spacing: 4) {
                    Text("Next 7 days").font(.system(size: 11, weight: .semibold))
                    if tab.nextDays.isEmpty {
                        Text("Nothing in the next 7 days.").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    ForEach(tab.nextDays) { d in
                        Text(d.label).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).padding(.top, 2)
                        ForEach(d.items) { item in ItemRow(item: item) }
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: "calendar.badge.exclamationmark").font(.system(size: 20)).foregroundStyle(.secondary)
                Text(tab?.help ?? "Calendar is loading.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func list(title: String, items: [CalendarItem], empty: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11, weight: .semibold))
            if items.isEmpty { Text(empty).font(.system(size: 10)).foregroundStyle(.secondary) }
            ForEach(items) { item in ItemRow(item: item) }
        }
    }
}

struct ItemRow: View {
    let item: CalendarItem
    var body: some View {
        HStack(spacing: 8) {
            Text(item.timeText).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary).frame(width: 44, alignment: .leading)
            Text(item.title).font(.system(size: 11)).lineLimit(1)
            Spacer(minLength: 0)
        }
        .help(item.title)
    }
}

struct MonthGridView: View {
    let model: UsagePanelModel
    let month: MonthGrid

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 0) {
                ForEach(Array(month.weekdaySymbols.enumerated()), id: \.offset) { _, s in
                    Text(s).font(.system(size: 9, weight: .medium)).foregroundStyle(.tertiary).frame(maxWidth: .infinity)
                }
            }
            ForEach(Array(month.weeks.enumerated()), id: \.offset) { _, week in
                HStack(spacing: 0) {
                    ForEach(Array(week.enumerated()), id: \.offset) { _, cell in
                        if let d = cell { dayCell(d) } else { Color.clear.frame(maxWidth: .infinity, minHeight: 30) }
                    }
                }
            }
        }
    }

    private func dayCell(_ d: MonthDay) -> some View {
        let selected = model.selectedDay == d.date
        return Button { model.selectedDay = selected ? nil : d.date } label: {
            VStack(spacing: 2) {
                Text("\(d.day)")
                    .font(.system(size: 11, weight: d.isToday ? .bold : .regular).monospacedDigit())
                    .foregroundStyle(d.isToday ? Color.white : Color.primary)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(d.isToday ? Color(hex: "#E8912D") : (selected ? Color.primary.opacity(0.12) : .clear)))
                Circle().fill(d.items.isEmpty ? Color.clear : Color(hex: "#E8912D")).frame(width: 4, height: 4)
            }
            .frame(maxWidth: .infinity, minHeight: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(d.items.isEmpty ? "No events" : "\(d.items.count) event\(d.items.count == 1 ? "" : "s")")
        .accessibilityLabel("\(d.day)\(d.isToday ? ", today" : ""), \(d.items.count) events")
    }
}

// MARK: - Window

/// Floating panel next to the pet. Natural height up to 80 % of the screen (max 680 pt), then it scrolls.
/// Shareable in screenshots (`sharingType = .readOnly`), and it stays open while macOS's screenshot tool is active.
@MainActor
final class UsagePanelWindow: NSPanel {
    let model: UsagePanelModel
    private let hosting: NSHostingView<UsagePanelView>
    private var outsideClickMonitor: Any?
    private var keyMonitor: Any?
    private var lastAnchor: NSRect = .zero
    var onClose: (() -> Void)?

    static let screenshotBundleIds: Set<String> = ["com.apple.screencaptureui", "com.apple.Screenshot",
                                                   "com.apple.screenshot.launcher"]

    init(model: UsagePanelModel) {
        self.model = model
        hosting = NSHostingView(rootView: UsagePanelView(model: model, scrollHeight: 100))
        hosting.sizingOptions = []
        super.init(contentRect: NSRect(x: 0, y: 0, width: UsagePanelView.width, height: 300),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        sharingType = .readOnly  // never excluded from screen capture
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        contentView = hosting
    }

    override var canBecomeKey: Bool { true }

    private func measure() -> (header: CGFloat, content: CGFloat) {
        let m = model.model()
        let fixed = NSHostingView(rootView: VStack(spacing: 0) { TabBar(model: model, tabs: m.tabs); FooterBar(model: model) }
            .frame(width: UsagePanelView.width))
        let content = NSHostingView(rootView: PageView(model: model, panel: m).frame(width: UsagePanelView.width))
        return (fixed.fittingSize.height + 2, content.fittingSize.height)
    }

    func show(near anchor: NSRect) {
        lastAnchor = anchor
        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
        let vf = screen?.visibleFrame ?? anchor
        let maxH = min(680, vf.height * 0.8)
        let (fixedH, contentH) = measure()
        let scrollH = max(80, min(contentH, maxH - fixedH))
        hosting.rootView = UsagePanelView(model: model, scrollHeight: scrollH)
        let size = NSSize(width: UsagePanelView.width, height: fixedH + scrollH)
        var x = anchor.minX - size.width - 6
        if x < vf.minX { x = anchor.maxX + 6 }
        var y = anchor.maxY - size.height
        x = min(max(x, vf.minX), vf.maxX - size.width)
        y = min(max(y, vf.minY), vf.maxY - size.height)
        setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        makeKeyAndOrderFront(nil)  // key, so ⌘R / ⌘, / ⌘Q and Esc reach it
        installMonitors()
    }

    func refit(anchor: NSRect? = nil) {
        guard isVisible else { return }
        show(near: anchor ?? lastAnchor)
    }

    func hide() {
        removeMonitors()
        orderOut(nil)
        onClose?()
    }

    /// true while macOS's screenshot tool (⌘⇧4 / ⌘⇧5 / Screenshot.app) is in front.
    static func screenshotToolActive() -> Bool {
        if let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier, screenshotBundleIds.contains(id) { return true }
        return NSWorkspace.shared.runningApplications.contains { app in
            app.isActive && (app.bundleIdentifier.map(screenshotBundleIds.contains) ?? false)
        }
    }

    private func installMonitors() {
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard !UsagePanelWindow.screenshotToolActive() else { return }  // stay open for the capture
                self?.hide()
            }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {  // Esc
                MainActor.assumeIsolated { self?.hide() }
                return nil
            }
            return event
        }
    }

    private func removeMonitors() {
        if let m = outsideClickMonitor { NSEvent.removeMonitor(m) }
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        outsideClickMonitor = nil
        keyMonitor = nil
    }

    /// "Copy snapshot": the current page at full height, 2x, on a solid background, as PNG on the clipboard.
    @discardableResult
    func copySnapshot(now: Date = Date()) -> Data? {
        guard let png = PanelSnapshot.png(model: model, now: now) else { return nil }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(png, forType: .png)
        return png
    }
}

enum PanelSnapshot {
    /// Renders the full page (no scroll clipping) in an offscreen window at 2x.
    @MainActor
    static func png(model: UsagePanelModel, now: Date) -> Data? {
        let view = NSHostingView(rootView: UsagePanelView(model: model, scrollHeight: nil, fixedNow: now)
            .background(Color(nsColor: .windowBackgroundColor)))
        let size = view.fittingSize
        view.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderFrontRegardless()
        view.layoutSubtreeIfNeeded()
        defer { window.orderOut(nil) }
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }
}
