// Owner: Bunny / UI lane (t2w). Phase 3: pomodoro countdown badge next to the pet. Click to stop.
// It counts down by itself (1 s TimelineView only while a pomodoro runs; nothing ticks when stopped).
import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class PomodoroModel {
    var state: PetPomodoroUIState?
    @ObservationIgnored var onStop: (() -> Void)?
}

struct PomodoroBadgeView: View {
    let model: PomodoroModel

    static func color(_ phase: PetPomodoroUIState.Phase) -> Color {
        phase == .work ? Color(red: 0.88, green: 0.30, blue: 0.22) : Color(red: 0.20, green: 0.66, blue: 0.42)
    }

    var body: some View {
        if let s = model.state {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Button {
                    model.onStop?()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: s.phase == .work ? "timer" : "cup.and.saucer.fill")
                            .font(.system(size: 9, weight: .bold))
                        Text(PetPomodoroUIState.mmss(s.remaining(at: ctx.date)))
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Capsule().fill(Self.color(s.phase)))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                }
                .buttonStyle(.plain)
                .help(s.phase == .work ? "Pomodoro: work. Click to stop." : "Pomodoro: break. Click to stop.")
                .accessibilityLabel("Pomodoro \(s.phase == .work ? "work" : "break"), \(PetPomodoroUIState.mmss(s.remaining(at: ctx.date))) left. Click to stop.")
            }
            .padding(3)
            .fixedSize()
        }
    }
}

/// Transparent child window beside the pet: right of the dragon's top, or left if there is no room.
@MainActor
final class PomodoroBadgeWindow: NSPanel {
    let model: PomodoroModel
    private let hosting: NSHostingView<PomodoroBadgeView>
    var anchor: NSRect = .zero

    init(model: PomodoroModel) {
        self.model = model
        hosting = NSHostingView(rootView: PomodoroBadgeView(model: model))
        super.init(contentRect: NSRect(x: 0, y: 0, width: 80, height: 24),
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

    func layoutNow() {
        guard model.state != nil else {
            if isVisible { orderOut(nil) }
            return
        }
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
        let vf = screen?.visibleFrame ?? anchor
        var x = anchor.maxX + 2
        if x + size.width > vf.maxX { x = anchor.minX - size.width - 2 }
        var y = anchor.maxY - size.height
        x = min(max(x, vf.minX), vf.maxX - size.width)
        y = min(max(y, vf.minY), vf.maxY - size.height)
        setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        if !isVisible { orderFrontRegardless() }
    }
}
