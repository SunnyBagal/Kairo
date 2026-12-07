// Owner: Bunny / UI lane (t2w). Usage panel, modeled on CodexBar's menu card (measurements in
// docs/codexbar-ui-notes.md; no CodexBar code). One card per agent, one bar per quota window,
// a 7-day chart per card, a global Tokens | Cost toggle, a collapsed Recent list at the bottom.
import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class UsagePanelModel {
    private(set) var readings: [PetUsageReading] = []
    private(set) var history: [PetCostSeries] = []
    private(set) var sections: [ProviderSection] = UsageLayout.build(readings: [], history: [])
    /// Phase 3: next calendar event within 12 h, nil when calendar is off or nothing is coming.
    var nextEvent: PetCalendarUIEvent?
    /// Enabled providers from config.json, in config order. nil until the app passes it.
    private(set) var enabledProviders: [String]?
    var threshold: Double = 90
    var lastRefresh: Date?
    var isMuted = false
    var soundName = SoundPlayer.defaultSoundName
    /// Global Tokens | Cost toggle for every chart. Persisted in UserDefaults.
    var metric: ChartMetric {
        didSet { if metric != oldValue { metric.save(defaults) } }
    }
    var recentExpanded = false {
        didSet { if recentExpanded != oldValue { onLayoutChange?() } }
    }
    /// Phase 2: last events shown by the pet, newest first, at most `recentLimit`.
    private(set) var recent: [RecentEvent] = []
    static let recentLimit = 5
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored var onToggleMute: (() -> Void)?
    @ObservationIgnored var onRefresh: (() -> Void)?
    /// Content height changed (Recent expanded): the window re-measures.
    @ObservationIgnored var onLayoutChange: (() -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        metric = ChartMetric.load(defaults)
    }

    /// Kept for callers and tests that want the flat per-account rows.
    var rows: [UsageAccountRow] { UsageAccountRow.rows(from: readings) }

    func record(_ event: PetUIEvent, at date: Date = Date()) {
        recent.removeAll { $0.id == event.id }
        recent.insert(RecentEvent(id: event.id, at: date,
                                  sourceLabel: PetSourceLabel.label(source: event.source, type: event.type),
                                  title: event.title, priority: event.priority), at: 0)
        if recent.count > Self.recentLimit { recent.removeLast(recent.count - Self.recentLimit) }
    }

    func update(readings: [PetUsageReading], threshold: Double, lastRefresh: Date?) {
        if self.readings != readings { self.readings = readings; rebuild() }
        if self.threshold != threshold { self.threshold = threshold }
        if self.lastRefresh != lastRefresh { self.lastRefresh = lastRefresh }
    }

    func update(enabledProviders: [String]?) {
        if self.enabledProviders != enabledProviders { self.enabledProviders = enabledProviders; rebuild() }
    }

    func update(history: [PetCostSeries]) {
        if self.history != history { self.history = history; rebuild() }
    }

    private func rebuild() {
        let s = UsageLayout.build(readings: readings, history: history, enabled: enabledProviders)
        if s != sections { sections = s }
    }
}

enum UsageFormat {
    static func hhmm(_ date: Date?) -> String {
        guard let date else { return "--:--" }
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }

    /// "4h 12m", "2d 3h", "38m", "<1m". nil when there is no reset time.
    static func countdown(to date: Date?, now: Date) -> String? {
        guard let date else { return nil }
        let s = Int(date.timeIntervalSince(now))
        if s <= 0 { return "resetting" }
        let m = s / 60, h = m / 60, d = h / 24
        if d > 0 { return "\(d)d \(h % 24)h" }
        if h > 0 { return "\(h)h \(m % 60)m" }
        if m > 0 { return "\(m)m" }
        return "<1m"
    }

    /// "resets in 2h 14m", "resetting", nil without a reset time.
    static func resetLine(to date: Date?, now: Date) -> String? {
        guard let c = countdown(to: date, now: now) else { return nil }
        return c == "resetting" ? "resetting now" : "resets in \(c)"
    }

    static func percent(_ v: Double?) -> String {
        guard let v else { return "–" }
        return "\(Int(v.rounded(.down)))%"
    }

    /// Bar colour: amber from 75 %, red from the alert threshold (default 90).
    static func level(_ v: Double?, threshold: Double) -> Color {
        guard let v else { return .secondary }
        if v >= threshold { return Color(red: 0.86, green: 0.18, blue: 0.16) }
        if v >= min(75, threshold) { return Color(red: 0.95, green: 0.62, blue: 0.07) }
        return Color(red: 0.2, green: 0.65, blue: 0.35)
    }
}

// MARK: - Views

struct UsagePanelView: View {
    let model: UsagePanelModel
    /// Height for the scroll area; nil = natural height (used to measure).
    var scrollHeight: CGFloat?

    static let width: CGFloat = 380

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(model: model)
            Divider().opacity(0.5)
            if let scrollHeight {
                ScrollView(.vertical) { PanelContent(model: model) }
                    .scrollIndicators(.automatic)
                    .frame(height: scrollHeight)
            } else {
                PanelContent(model: model)
            }
        }
        .frame(width: Self.width)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct PanelHeader: View {
    let model: UsagePanelModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let e = model.nextEvent {
                NextEventLine(event: e)
            }
            controls
        }
    }

    private var controls: some View {
        @Bindable var model = model
        return HStack(spacing: 8) {
            Text("Usage").font(.system(size: 13, weight: .semibold))
            Picker("Chart", selection: $model.metric) {
                ForEach(ChartMetric.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 124)
            .help("Show every chart as tokens or as cost")
            Spacer()
            Text(UsageFormat.hhmm(model.lastRefresh))
                .font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                .help("Last refresh. Alerts at \(Int(model.threshold))%.")
            if model.onRefresh != nil {
                Button { model.onRefresh?() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("Refresh now")
            }
            Button { model.onToggleMute?() } label: {
                Image(systemName: model.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 16)
            }
            .buttonStyle(.borderless)
            .help(model.isMuted ? "Alert sound is muted. Click to unmute."
                  : model.soundName == "none" ? "Alert sound is off in config.json (alertSound: none)"
                  : "Mute alert sound (\(model.soundName))")
            .accessibilityLabel(model.isMuted ? "Unmute" : "Mute")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
}

/// Phase 3 panel top line: "Interview with X in 42 min". Hidden past the 12 h horizon or once over.
struct NextEventLine: View {
    let event: PetCalendarUIEvent

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            if let line = event.line(at: ctx.date) {
                HStack(spacing: 6) {
                    Image(systemName: "calendar").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(line.when == "now" ? Color.orange : Color.secondary)
                    Text(line.title).font(.system(size: 11, weight: .medium)).lineLimit(1).truncationMode(.tail)
                    Text(line.when).font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(line.when == "now" ? Color.orange : Color.secondary)
                        .fixedSize()
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 2)
                .help("\(line.title) \(line.when)")
                .accessibilityElement(children: .combine)
            }
        }
    }
}

struct PanelContent: View {
    let model: UsagePanelModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            VStack(alignment: .leading, spacing: 10) {
                ForEach(model.sections) { section in
                    SectionView(section: section, threshold: model.threshold, metric: model.metric, now: ctx.date)
                }
                RecentSection(model: model)
            }
            .padding(10)
        }
    }
}

private struct CardBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.055)))
    }
}

struct SectionView: View {
    let section: ProviderSection
    let threshold: Double
    let metric: ChartMetric
    let now: Date

    var body: some View {
        if section.isGroup {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Circle().fill(ChartData.brandColor(section.provider)).frame(width: 7, height: 7)
                    Text(section.name).font(.system(size: 13, weight: .semibold))
                    Spacer()
                }
                if let e = section.errorMessage {
                    Label(e, systemImage: "xmark.octagon.fill")
                        .font(.system(size: 10)).foregroundStyle(.red).lineLimit(2).help(e)
                }
                ForEach(section.cards) { card in
                    AccountCardView(card: card, threshold: threshold, metric: metric, now: now, inGroup: true)
                }
                ForEach(section.charts) { c in
                    DailyChartView(series: c.series, metric: metric, title: c.title)
                        .modifier(CardBackground())
                }
            }
            .modifier(CardBackground())
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(section.cards) { card in
                    AccountCardView(card: card, threshold: threshold, metric: metric, now: now, inGroup: false)
                }
                ForEach(section.charts) { c in
                    DailyChartView(series: c.series, metric: metric, title: c.title)
                        .modifier(CardBackground())
                }
            }
        }
    }
}

struct AccountCardView: View {
    let card: AccountCardModel
    let threshold: Double
    let metric: ChartMetric
    let now: Date
    let inGroup: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if let p = card.placeholder {
                placeholder(p)
                if case .series(let s) = card.chart { DailyChartView(series: s, metric: metric) }
            } else {
                if let e = card.errorMessage {
                    Text(e)
                        .font(.system(size: 10))
                        .foregroundStyle(card.freshness == .error ? Color.red : Color.orange)
                        .lineLimit(2).help(e)
                }
                ForEach(card.windows) { w in
                    WindowRowView(row: w, threshold: threshold, now: now, dimmed: card.freshness != .fresh)
                }
                switch card.chart {
                case .series(let s): DailyChartView(series: s, metric: metric)
                case .none: noHistoryNote
                case .inGroupChart: EmptyView()
                }
            }
        }
        .modifier(CardBackground())
    }

    private var header: some View {
        HStack(spacing: 6) {
            if inGroup {
                Text(card.label ?? card.name).font(.system(size: 12, weight: .semibold))
                    .help(card.labelAssumed ? "No label for this account in config.json; shown as Personal." : "")
            } else {
                Circle().fill(ChartData.brandColor(card.provider)).frame(width: 7, height: 7)
                Text(card.name).font(.system(size: 13, weight: .semibold))
                if let l = card.label { Text(l).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 4)
            if card.placeholder == nil, card.asOf != nil {
                Text("as of \(UsageFormat.hhmm(card.asOf))")
                    .font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
            }
            badge
        }
    }

    @ViewBuilder private var badge: some View {
        switch card.freshness {
        case .stale?: Badge(text: "stale", color: .orange).help(card.errorMessage ?? "Showing the last good value")
        case .error?: Badge(text: "error", color: .red).help(card.errorMessage ?? "Fetch failed")
        default: EmptyView()
        }
    }

    @ViewBuilder private func placeholder(_ p: CardPlaceholder) -> some View {
        switch p {
        case .notSetUp:
            VStack(alignment: .leading, spacing: 2) {
                Text("Not set up, see docs/claude-two-accounts.md")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        case .noData:
            Text("No data yet").font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private var noHistoryNote: some View {
        Text("No history yet").font(.system(size: 10)).foregroundStyle(.tertiary)
    }
}

struct Badge: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold))
            .padding(.horizontal, 6).padding(.vertical, 1.5)
            .foregroundStyle(color)
            .background(Capsule().fill(color.opacity(0.16)))
    }
}

struct WindowRowView: View {
    let row: UsageWindowRow
    let threshold: Double
    let now: Date
    let dimmed: Bool

    private var pct: Double? { row.reading.usedPercent }

    var body: some View {
        if row.reading.isBilling && pct == nil {
            HStack {
                Text(row.title).font(.system(size: 11, weight: .medium))
                Spacer()
                Text(row.reading.detail ?? "–").font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(row.title).font(.system(size: 11, weight: .medium))
                    Text(UsageFormat.percent(pct))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(pct == nil ? Color.secondary : UsageFormat.level(pct, threshold: threshold))
                    Spacer(minLength: 4)
                    if let r = UsageFormat.resetLine(to: row.reading.resetsAt, now: now) {
                        Text(r).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                MiniBar(value: pct, color: UsageFormat.level(pct, threshold: threshold))
                    .frame(height: 6)
                    .opacity(dimmed ? 0.5 : 1)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

struct MiniBar: View {
    let value: Double?
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule().fill(color)
                    .frame(width: geo.size.width * CGFloat(min(max((value ?? 0) / 100, 0), 1)))
            }
        }
    }
}

/// "Recent" events at the bottom, collapsed by default: time, source, title. Last 5 only.
struct RecentSection: View {
    let model: UsagePanelModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                model.recentExpanded.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: model.recentExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold)).frame(width: 10)
                    Text("Recent").font(.system(size: 11, weight: .semibold))
                    Text("(\(model.recent.count))").font(.system(size: 10)).foregroundStyle(.tertiary)
                    Spacer()
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if model.recentExpanded {
                if model.recent.isEmpty {
                    Text("No events yet").font(.system(size: 11)).foregroundStyle(.tertiary).padding(.leading, 14)
                } else {
                    ForEach(model.recent) { e in
                        HStack(spacing: 8) {
                            Text(UsageFormat.hhmm(e.at))
                                .font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                                .frame(width: 34, alignment: .leading)
                            SourceTag(label: e.sourceLabel).frame(width: 58, alignment: .leading)
                            Text(e.title)
                                .font(.system(size: 11, weight: e.priority == .high ? .semibold : .regular))
                                .lineLimit(1).truncationMode(.tail)
                            Spacer(minLength: 0)
                        }
                        .padding(.leading, 14)
                        .help(e.title)
                    }
                }
            }
        }
        .padding(.horizontal, 4)
    }
}

// MARK: - Window

/// Floating panel next to the pet. Natural height up to 80 % of the screen (max 680 pt), then it scrolls.
@MainActor
final class UsagePanelWindow: NSPanel {
    let model: UsagePanelModel
    private let hosting: NSHostingView<UsagePanelView>
    private var outsideClickMonitor: Any?
    private var keyMonitor: Any?
    var onClose: (() -> Void)?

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
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        contentView = hosting
    }

    override var canBecomeKey: Bool { true }

    /// Natural heights of the header and the scrollable content, measured offscreen.
    private func measure() -> (header: CGFloat, content: CGFloat) {
        let h = NSHostingView(rootView: PanelHeader(model: model).frame(width: UsagePanelView.width))
        let c = NSHostingView(rootView: PanelContent(model: model).frame(width: UsagePanelView.width))
        return (h.fittingSize.height + 1, c.fittingSize.height)
    }

    func show(near anchor: NSRect) {
        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
        let vf = screen?.visibleFrame ?? anchor
        let maxH = min(680, vf.height * 0.8)
        let (headerH, contentH) = measure()
        let scrollH = max(60, min(contentH, maxH - headerH))
        hosting.rootView = UsagePanelView(model: model, scrollHeight: scrollH)
        let size = NSSize(width: UsagePanelView.width, height: headerH + scrollH)
        // Prefer to the left of the pet, else right; top aligned with the pet's top.
        var x = anchor.minX - size.width - 6
        if x < vf.minX { x = anchor.maxX + 6 }
        var y = anchor.maxY - size.height
        x = min(max(x, vf.minX), vf.maxX - size.width)
        y = min(max(y, vf.minY), vf.maxY - size.height)
        setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        orderFrontRegardless()
        installMonitors()
    }

    /// Re-measure after the content changes while open (rows, history, Recent expanded).
    func refit(anchor: NSRect) {
        guard isVisible else { return }
        show(near: anchor)
    }

    func hide() {
        removeMonitors()
        orderOut(nil)
        onClose?()
    }

    private func installMonitors() {
        guard outsideClickMonitor == nil else { return }
        // Clicks in other apps: close. (Mouse-down global monitors need no Accessibility permission.)
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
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
}
