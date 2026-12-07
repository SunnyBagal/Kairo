// Owner: Bunny / UI lane (t2w). Speech bubble stack above the pet.
import AppKit
import Observation
import SwiftUI

struct BubbleItem: Identifiable, Equatable {
    let id: String
    let source: String
    /// Display label from PetSourceLabel ("Claude", "Codex", "GitHub", "Railway", "Usage", ...).
    var sourceLabel: String = ""
    let title: String
    let body: String
    let priority: PetUIPriority
    let createdAt: Date
    /// nil = stays until clicked (high priority).
    let expiresAt: Date?
}

/// Newest first. high priority stays until clicked; low/normal expire after their ttl.
/// Bounded so that event spam cannot grow memory or the view: the oldest non-high items are dropped.
@MainActor
@Observable
final class BubbleStore {
    static let maxVisible = 3
    static let maxStored = 30

    private(set) var items: [BubbleItem] = []
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var now: () -> Date = Date.init

    var visible: ArraySlice<BubbleItem> { items.prefix(Self.maxVisible) }
    var hiddenCount: Int { max(items.count - Self.maxVisible, 0) }

    func add(_ event: PetUIEvent) {
        let t = now()
        // Same id again (e.g. a retried notify): replace instead of stacking.
        items.removeAll { $0.id == event.id }
        let item = BubbleItem(
            id: event.id, source: event.source,
            sourceLabel: PetSourceLabel.label(source: event.source, type: event.type),
            title: event.title, body: event.body,
            priority: event.priority, createdAt: t,
            expiresAt: event.priority == .high ? nil : t.addingTimeInterval(event.ttl))
        items.insert(item, at: 0)
        while items.count > Self.maxStored {
            if let idx = items.lastIndex(where: { $0.priority != .high }) {
                items.remove(at: idx)
            } else {
                items.removeLast()
            }
        }
        scheduleExpiry()
        onChange?()
    }

    func dismiss(id: String) {
        items.removeAll { $0.id == id }
        scheduleExpiry()
        onChange?()
    }

    func dismissAll() {
        items.removeAll()
        scheduleExpiry()
        onChange?()
    }

    func expire() {
        let t = now()
        let before = items.count
        items.removeAll { ($0.expiresAt.map { $0 <= t }) ?? false }
        if items.count != before { onChange?() }
        scheduleExpiry()
    }

    /// One timer for the whole stack, armed for the next expiry only. No timer when nothing expires.
    private func scheduleExpiry() {
        timer?.invalidate()
        timer = nil
        guard let next = items.compactMap(\.expiresAt).min() else { return }
        let t = Timer(fire: max(next, now().addingTimeInterval(0.05)), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.expire() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
}

struct BubbleStackView: View {
    let store: BubbleStore
    /// true when the stack sits above the pet (tail points down).
    var tailDown: Bool = true

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if !tailDown { Spacer(minLength: 0) }
            if store.hiddenCount > 0 {
                Button {
                    store.dismissAll()
                } label: {
                    Text("+\(store.hiddenCount) more · clear all")
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(.black.opacity(0.65)))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }
            // Oldest of the visible ones at the top, newest next to the pet.
            ForEach(Array(store.visible.reversed())) { item in
                BubbleCard(item: item) { store.dismiss(id: item.id) }
                    .transition(.opacity)
            }
        }
        .padding(6)
        .fixedSize()
    }
}

struct BubbleCard: View {
    let item: BubbleItem
    let onDismiss: () -> Void

    private var accent: Color {
        switch item.priority {
        case .high: Color(red: 0.86, green: 0.18, blue: 0.16)
        case .normal: Color.accentColor
        case .low: Color.secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if item.priority == .high {
                    Image(systemName: "flame.fill").foregroundStyle(accent)
                }
                Text(item.title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(2)
                Spacer(minLength: 4)
                SourceTag(label: item.sourceLabel.isEmpty ? item.source : item.sourceLabel)
            }
            if !item.body.isEmpty {
                Text(item.body)
                    .font(.system(size: 11))
                    .foregroundStyle(.primary.opacity(0.85))
                    .lineLimit(6)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if item.priority == .high {
                Text("click to dismiss")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .frame(width: 290, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.regularMaterial)
                .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(accent.opacity(item.priority == .high ? 0.9 : 0.35), lineWidth: item.priority == .high ? 1.5 : 1)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onDismiss)
        .help("Click to dismiss")
    }
}

/// Small capsule with the event's source label. Colour is a hint only; the text carries the meaning.
struct SourceTag: View {
    let label: String

    static func color(for label: String) -> Color {
        switch label {
        case "Usage": Color(red: 0.86, green: 0.18, blue: 0.16)
        case "Claude": Color(red: 0.85, green: 0.47, blue: 0.30)
        case "Codex": Color(red: 0.25, green: 0.55, blue: 0.85)
        case "GitHub": Color(red: 0.55, green: 0.45, blue: 0.85)
        case "Railway": Color(red: 0.75, green: 0.35, blue: 0.75)
        case "Calendar": Color(red: 0.95, green: 0.55, blue: 0.15)
        default: Color.secondary
        }
    }

    var body: some View {
        Text(label)
            .font(.system(size: 9, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 1.5)
            .foregroundStyle(Self.color(for: label))
            .background(Capsule().fill(Self.color(for: label).opacity(0.16)))
            .fixedSize()
    }
}

/// Transparent child window that hugs the bubble stack and follows the pet.
@MainActor
final class BubbleWindow: NSPanel {
    private let hosting: NSHostingView<BubbleStackView>
    let store: BubbleStore
    private var layoutPending = false
    /// Frame of the pet window, in screen coordinates; set by the controller.
    var anchor: NSRect = .zero

    init(store: BubbleStore) {
        self.store = store
        hosting = NSHostingView(rootView: BubbleStackView(store: store))
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        // No .fullScreenAuxiliary: the pet stays out of other apps' full-screen Spaces (e.g. a full-screen video).
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        contentView = hosting
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Lays out one throwaway bubble at launch so SwiftUI's first-render cost (~45 ms measured)
    /// is paid before the first real event, not during a burst.
    func prewarm() {
        let warm = NSHostingView(rootView: BubbleCard(item: BubbleItem(
            id: "warm", source: "kairo", title: "warm", body: "warm", priority: .high,
            createdAt: Date(), expiresAt: nil), onDismiss: {}))
        warm.layoutSubtreeIfNeeded()
        _ = warm.fittingSize
        hosting.layoutSubtreeIfNeeded()
        _ = hosting.fittingSize
    }

    /// Coalesces bursts: many store changes in one run-loop turn cause one layout pass.
    func setNeedsLayout() {
        guard !layoutPending else { return }
        layoutPending = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.layoutPending = false
                self?.layoutNow()
            }
        }
    }

    func layoutNow() {
        guard !store.items.isEmpty else {
            if isVisible { orderOut(nil) }
            return
        }
        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? anchor
        // Decide side first (above unless it does not fit), then measure.
        hosting.rootView = BubbleStackView(store: store, tailDown: true)
        hosting.layoutSubtreeIfNeeded()
        var size = hosting.fittingSize
        size.width = max(size.width, 1); size.height = max(size.height, 1)
        let above = anchor.maxY + size.height <= visibleFrame.maxY
        if !above { hosting.rootView = BubbleStackView(store: store, tailDown: false) }
        var origin = NSPoint(x: anchor.midX - size.width / 2,
                             y: above ? anchor.maxY - 8 : anchor.minY - size.height + 8)
        origin.x = min(max(origin.x, visibleFrame.minX), visibleFrame.maxX - size.width)
        origin.y = min(max(origin.y, visibleFrame.minY), visibleFrame.maxY - size.height)
        setFrame(NSRect(origin: origin, size: size), display: true)
        if !isVisible { orderFrontRegardless() }
    }
}
