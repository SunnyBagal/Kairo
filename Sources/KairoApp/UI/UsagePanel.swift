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
    var selectedTab = "overview" {
        didSet {
            guard selectedTab != oldValue else { return }
            if !Self.nonProviderTabs.contains(selectedTab) { lastProvider = selectedTab }
            onLayoutChange?()
        }
    }
    nonisolated static let nonProviderTabs: Set<String> = ["overview", "calendar", "pomodoro"]
    static let lastProviderDefaultsKey = "Kairo.menuBarProvider"
    /// The provider tab the user last opened (a tab click or an Overview row). The menu bar rings show its usage.
    /// Persisted, so the rings keep showing it after a relaunch.
    private(set) var lastProvider: String? {
        didSet { if lastProvider != oldValue { defaults.set(lastProvider, forKey: Self.lastProviderDefaultsKey) } }
    }
    /// Index into the Claude page's accounts (Personal, Work, ...).
    var accountIndex: [String: Int] = [:] { didSet { onLayoutChange?() } }
    /// Calendar: the day whose events are listed under the grid.
    var selectedDay: String? { didSet { if selectedDay != oldValue { onLayoutChange?() } } }
    /// Global Tokens | Cost toggle for every chart. Persisted.
    var metric: ChartMetric { didSet { if metric != oldValue { metric.save(defaults) } } }
    var recentExpanded = false { didSet { if recentExpanded != oldValue { onLayoutChange?() } } }
    private(set) var recent: [RecentEvent] = []
    static let recentLimit = 5
    /// v0.2.3 Pomodoro tab: the running timer (nil = stopped) and the focus log.
    var pomodoroStatus: PomodoroStatus? { didSet { if pomodoroStatus != oldValue { onLayoutChange?() } } }
    var pomodoroSessions: [PomodoroSession] = [] { didSet { if pomodoroSessions != oldValue { onLayoutChange?() } } }
    /// The lengths the user picked in the tab (minutes). Persisted; the first default comes from config.json.
    var pomodoroWork: Int { didSet { if !applyingDefaults { defaults.set(pomodoroWork, forKey: Self.pomodoroWorkKey) } } }
    var pomodoroBreak: Int { didSet { if !applyingDefaults { defaults.set(pomodoroBreak, forKey: Self.pomodoroBreakKey) } } }
    @ObservationIgnored private var applyingDefaults = false
    static let pomodoroWorkKey = "Kairo.pomodoroWork"
    static let pomodoroBreakKey = "Kairo.pomodoroBreak"
    @ObservationIgnored var onPomodoroStart: ((Int, Int) -> Void)?
    @ObservationIgnored var onPomodoroStop: (() -> Void)?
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
        let w = defaults.integer(forKey: Self.pomodoroWorkKey), b = defaults.integer(forKey: Self.pomodoroBreakKey)
        pomodoroWork = Pomodoro.workRange.contains(w) ? w : 25
        pomodoroBreak = Pomodoro.breakRange.contains(b) ? b : 5
        lastProvider = defaults.string(forKey: Self.lastProviderDefaultsKey)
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
        PanelBuilder.build(readings: readings, history: history, enabled: enabledProviders, calendar: calendarTab,
                           pomodoro: PomodoroTabBuilder.build(status: pomodoroStatus, sessions: pomodoroSessions, now: now),
                           now: now)
    }

    /// config.json pomodoro lengths, used only until the user picks their own in the tab.
    func setPomodoroDefaults(work: Int, rest: Int) {
        applyingDefaults = true
        defer { applyingDefaults = false }
        if defaults.object(forKey: Self.pomodoroWorkKey) == nil, Pomodoro.workRange.contains(work) { pomodoroWork = work }
        if defaults.object(forKey: Self.pomodoroBreakKey) == nil, Pomodoro.breakRange.contains(rest) { pomodoroBreak = rest }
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
        if used >= threshold { return .red }
        if used >= min(75, threshold) { return .orange }
        return Color(nsColor: .systemMint)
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

    static let width: CGFloat = 400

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
                    .id(model.selectedTab)
                    .frame(height: scrollHeight)
            } else {
                PageView(model: model, panel: m)
            }
            Divider().opacity(0.5)
            FooterBar(model: model)
        }
        .frame(width: Self.width)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct TabBar: View {
    let model: UsagePanelModel
    let tabs: [PanelTab]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            strip(labels: true)
            strip(labels: false)
            ScrollView(.horizontal) { strip(labels: true) }
        }
        .padding(8)
    }

    private func strip(labels: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(tabs) { tab in
                let selected = model.selectedTab == tab.id
                Button { model.selectedTab = tab.id } label: {
                    VStack(spacing: 4) {
                        TabIcon(tab: tab, size: 20)
                        if labels {
                            Text(tab.title)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(selected ? .primary : .secondary)
                                .fixedSize()
                        }
                    }
                    .padding(.horizontal, 4)
                    .frame(minWidth: 36, maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .buttonStyle(PanelButtonStyle(selected: selected))
                .help(tab.title)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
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
            case "pomodoro": PomodoroPage(model: model, tab: panel.pomodoro)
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
        HStack(spacing: 4) {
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
        .buttonStyle(PanelButtonStyle(footer: true))
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8).padding(.vertical, 4)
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
            if page.accounts.count > 1 {
                Picker("Account", selection: Binding(get: { index }, set: { model.accountIndex[page.provider] = $0 })) {
                    ForEach(Array(page.accounts.enumerated()), id: \.offset) { i, a in Text(a.label ?? a.displayName).tag(i) }
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let account {
                let warnings = [page.errorMessage, account.problem].compactMap { $0 }
                if let message = page.errorMessage {
                    PanelNotice(message: message, isError: true)
                }
                if let message = account.problem, message != page.errorMessage {
                    PanelNotice(message: message, isError: account.freshness == .error)
                }
                if account.notSetUp {
                    Text("Not set up, see docs/claude-two-accounts.md").font(.system(size: 11)).foregroundStyle(.secondary)
                } else if account.noData {
                    Text("No data yet").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if !account.windows.isEmpty {
                    VStack(spacing: 8) {
                        ForEach(account.windows) { window in
                            if window.id != account.windows.first?.id { Divider() }
                            QuotaRow(line: window, threshold: model.threshold, accountWarnings: warnings)
                        }
                    }
                    .padding(12)
                    .panelGroup()
                }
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

    /// "Work, updated 3 min ago" (the status is lower-cased after the account label).
    static func subtitle(label: String?, status: String) -> String {
        guard let label, !label.isEmpty else { return status }
        return label + ", " + status.prefix(1).lowercased() + status.dropFirst()
    }

    var body: some View {
        HStack(spacing: 12) {
            TabIcon(tab: PanelTab(id: page.provider, title: page.name, badge: ProviderStyle.badge(page.provider),
                                  symbol: ProviderStyle.symbol(page.provider), accent: page.accent), size: 32)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(page.name).font(.system(size: 17, weight: .semibold))
                    if let plan = account.plan {
                        Text(plan).font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(Color(hex: page.accent).opacity(0.15), in: Capsule())
                    }
                }
                Text(Self.subtitle(label: account.label,
                                   status: account.updated ?? (account.notSetUp ? "Not set up" : "No reading yet")))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .help(account.labelAssumed ? "No label for this account in config.json. Shown as Personal." : "")
            }
            Spacer(minLength: 0)
            FreshnessLabel(freshness: account.freshness)
        }
        .padding(.horizontal, 4)
    }
}

struct FreshnessLabel: View {
    let freshness: UsageReading.Freshness?

    var body: some View {
        if freshness == .stale || freshness == .error {
            let failed = freshness == .error
            HStack(spacing: 4) {
                Image(systemName: failed ? "exclamationmark.triangle.fill" : "clock")
                    .foregroundStyle(failed ? Color.red : .orange)
                Text(failed ? "Error" : "Stale").foregroundStyle(.secondary)
            }
            .font(.system(size: 10, weight: .medium))
            .fixedSize()
        }
    }
}

struct PanelNotice: View {
    let message: String
    let isError: Bool

    var body: some View {
        let tint = isError ? Color.red : .orange
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(tint)
            Text(message == "not returned in last refresh" ? "Some readings were missing from the last refresh." : message)
                .fixedSize(horizontal: false, vertical: true)
                .help(message)
        }
        .font(.system(size: 11))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct QuotaRow: View {
    let line: WindowLine
    let threshold: Double
    let accountWarnings: [String]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let level = UsageFormat.level(line.usedPercent, threshold: threshold)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if line.title.hasPrefix("Gemini "), let logo = LogoStore.resolved("gemini", scheme: scheme) {
                    Image(nsImage: logo).resizable().scaledToFit().frame(width: 14, height: 14)
                        .accessibilityHidden(true)
                }
                Text(line.title).font(.system(size: 12, weight: .semibold))
                if let reset = line.resetText {
                    Text(reset).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if line.isBilling {
                    Text(line.detail ?? "–").font(.system(size: 11)).foregroundStyle(.secondary)
                } else if let left = line.leftPercent {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(UsageFormat.percent(left))
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle((line.usedPercent ?? 0) >= threshold ? level : .primary)
                        Text("left").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .fixedSize()
                } else {
                    Text("Unavailable").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            if !line.isBilling, let used = line.usedPercent {
                PaceMeter(used: used, pace: line.pace, color: level, dimmed: line.freshness != .fresh)
                    .help("\(UsageFormat.percent(used)) used")
                if let pace = line.pace { PaceLabel(pace: pace) }
            }
            if let message = line.errorMessage, line.freshness != .fresh, !accountWarnings.contains(message) {
                Text(message).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }
}

struct PaceLabel: View {
    let pace: Pace

    var body: some View {
        HStack(spacing: 4) {
            if pace.kind == .deficit {
                Image(systemName: "arrow.up.right").foregroundStyle(.orange)
            }
            Text(pace.text).foregroundStyle(.secondary)
        }
        .font(.system(size: 11).monospacedDigit())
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
            VStack(alignment: .leading, spacing: 8) {
                if let title = b.title { Text(title).font(.system(size: 12, weight: .semibold)) }
                switch b.state {
                case .noHistory:
                    note("No history", detail: "This provider keeps no local usage log.")
                case .error where b.days.isEmpty:
                    note("History unavailable", detail: b.errorMessage, warn: true)
                default:
                    if b.state == .error, let message = b.errorMessage {
                        PanelNotice(message: "Showing the last saved history. \(message)", isError: false)
                    }
                    if !b.days.contains(where: { !$0.missing }) {
                        note("No history yet", detail: nil)
                    } else if !b.days.contains(where: { $0.tokens > 0 || ($0.costUSD ?? 0) > 0 }) {
                        note("No usage recorded in the last 30 days", detail: nil)
                    } else {
                        StatsGridView(stats: b.stats)
                        @Bindable var model = model
                        DailyBarChart(days: b.days, metric: $model.metric, accent: accent)
                        Divider()
                        RecentWindowsView(windows: b.recentWindows)
                        if let top = b.topModel {
                            Divider()
                            TopModelView(top: top, accent: accent)
                        }
                    }
                }
            }
            .padding(12)
            .panelGroup()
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
        .help(detail ?? text)
    }
}

/// Only the fields the data has (never a fake 0).
struct StatsGridView: View {
    let stats: StatsGrid

    var body: some View {
        let cells: [(String, String)] = [
            stats.todayCostUSD.map { ("Today", ChartFormat.money($0)) }
                ?? stats.todayTokens.flatMap { $0 > 0 ? ("Today", ChartFormat.tokens(Double($0)) + " tokens") : nil },
            stats.cost30dUSD.map { ("30-day cost", (stats.cost30dPartial ? "≥ " : "") + ChartFormat.money($0)) },
            stats.tokens30d.map { ("30-day tokens", ChartFormat.tokens(Double($0))) },
            stats.requests30d.map { ("Requests", "\($0)") },
        ].compactMap { $0 }
        if !cells.isEmpty {
            // All tiles in one row when there are three or fewer, else two per row (never an orphan beside a gap).
            let columns = cells.count <= 3 ? cells.count : 2
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: max(columns, 1)), spacing: 8) {
                ForEach(cells, id: \.0) { title, value in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
                        Text(value).font(.system(size: 17, weight: .semibold).monospacedDigit())
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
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
                Text("Weekly usage").font(.system(size: 12, weight: .semibold))
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                    ForEach(windows) { w in
                        GridRow {
                            HStack(spacing: 6) {
                                Text(w.label).font(.system(size: 11))
                                if w.partial {
                                    Text("Partial").font(.system(size: 10)).foregroundStyle(.secondary).help("Partial estimate")
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Text(w.costUSD.map(ChartFormat.money) ?? "")
                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                .gridColumnAlignment(.trailing)
                            Text(ChartFormat.tokens(Double(w.tokens)) + " tokens")
                                .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                                .gridColumnAlignment(.trailing)
                        }
                        .help("\(w.startDate) to \(w.endDate)")
                    }
                }
            }
        }
    }
}

struct TopModelView: View {
    let top: TopModel
    var accent: Color = .accentColor

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("Top model").font(.system(size: 12, weight: .semibold))
                Spacer()
                if let c = top.costUSD {
                    Text(ChartFormat.money(c)).font(.system(size: 11, weight: .medium).monospacedDigit())
                }
            }
            HStack(spacing: 8) {
                Text(top.name).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
                if let share = top.share {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.1))
                            Capsule().fill(accent).frame(width: g.size.width * CGFloat(min(max(share, 0), 1)))
                        }
                    }
                    .frame(height: 5)
                    Text("\(Int((share * 100).rounded()))%").font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                        .frame(width: 30, alignment: .trailing)
                }
            }
            Text(top.footnote).font(.system(size: 10)).foregroundStyle(.secondary)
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
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 16) {
                        Text("Quota used").font(.system(size: 13, weight: .semibold))
                        Spacer(minLength: 0)
                        ForEach(["5-hour", "Weekly"], id: \.self) { title in
                            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                                .frame(width: OverviewRowView.columnWidth, alignment: .trailing)
                        }
                    }
                    .padding(.horizontal, 12).padding(.bottom, 8)
                    VStack(spacing: 0) {
                        ForEach(panel.overview) { row in
                            if row.id != panel.overview.first?.id { Divider().padding(.leading, 44) }
                            Button { model.select(row: row, in: panel) } label: {
                                OverviewRowView(row: row, threshold: model.threshold, panel: panel)
                            }
                            .buttonStyle(PanelButtonStyle())
                            .help("Open \(row.label)")
                        }
                    }
                    .panelGroup()
                }
            }
            RecentSection(model: model)
        }
    }
}

struct OverviewRowView: View {
    let row: OverviewRow
    let threshold: Double
    let panel: PanelModel
    static let columnWidth: CGFloat = 76

    var body: some View {
        let tab = panel.tabs.first { $0.id == row.tab }
        let account = panel.providers.first { $0.id == row.tab }?.accounts.first { $0.id == row.accountKey }
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 16) {
                HStack(spacing: 8) {
                    if let tab { TabIcon(tab: tab, size: 24) }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(tab?.title ?? row.label).font(.system(size: 13, weight: .semibold))
                        if account?.label != nil || row.freshness == .stale || row.freshness == .error {
                            HStack(spacing: 8) {
                                if let label = account?.label {
                                    Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
                                        .lineLimit(1).truncationMode(.middle)
                                }
                                FreshnessLabel(freshness: row.freshness)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if row.notSetUp {
                    Text("Not set up").font(.system(size: 11)).foregroundStyle(.secondary)
                } else {
                    mini("5-hour", row.fiveHourPercent)
                    mini("Weekly", row.weeklyPercent)
                }
            }
            if let pace = row.worstPace {
                PaceLabel(pace: pace).padding(.leading, 32)
            }
        }
        .padding(12)
        .accessibilityElement(children: .combine)
    }

    private func mini(_ title: String, _ used: Double?) -> some View {
        let color = UsageFormat.level(used, threshold: threshold)
        return VStack(alignment: .trailing, spacing: 4) {
            Text(UsageFormat.percent(used))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle((used ?? 0) >= threshold ? color : .primary)
            if used != nil {
                ThickBar(used: used, color: color).frame(height: 5)
            }
        }
        .frame(width: Self.columnWidth, alignment: .trailing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(used == nil ? "Unavailable" : "\(UsageFormat.percent(used)) used")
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
        .padding(.horizontal, 8).padding(.vertical, 4)
    }
}

// MARK: - Calendar

struct CalendarPage: View {
    let model: UsagePanelModel
    let tab: CalendarTab?

    var body: some View {
        if let tab, tab.state == .ok, let month = tab.month {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(month.title).font(.system(size: 17, weight: .semibold))
                    MonthGridView(model: model, month: month)
                }
                .padding(12)
                .panelGroup()
                if let sel = model.selectedDay, let day = month.weeks.flatMap({ $0 }).compactMap({ $0 }).first(where: { $0.date == sel }) {
                    list(title: "\(day.day) \(month.title.split(separator: " ").first ?? "")", items: day.items,
                         empty: "No events on this day.")
                }
                list(title: "Today", items: tab.today, empty: "No events today.")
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
            .padding(12)
            .panelGroup()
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
                    Text(s).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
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
