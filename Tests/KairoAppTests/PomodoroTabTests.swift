import AppKit
import Foundation
import KairoCore
import Testing
@testable import KairoApp

/// v0.2.3: the panel's Pomodoro tab (set your own timer, log, focus by hour).
@Suite @MainActor struct PomodoroTabTests {
    private func makeModel(_ suite: String) -> (UsagePanelModel, UserDefaults) {
        let name = "com.kairo.tests.pomodoro-tab.\(suite)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return (UsagePanelModel(defaults: defaults), defaults)
    }

    @Test func thePanelHasAPomodoroTabAfterCalendar() {
        let (model, _) = makeModel("tabs")
        let panel = model.model(now: Date())
        #expect(panel.tabs.map(\.id).suffix(2) == ["calendar", "pomodoro"])
        #expect(panel.pomodoro != nil)
        // Opening it never becomes the menu bar's provider.
        model.selectedTab = "pomodoro"
        #expect(model.lastProvider != "pomodoro")
    }

    @Test func startAndStopReachTheTimerWithTheChosenLengths() {
        let (model, defaults) = makeModel("start")
        var started: (Int, Int)?
        var stopped = false
        model.onPomodoroStart = { started = ($0, $1) }
        model.onPomodoroStop = { stopped = true }
        model.pomodoroWork = 50
        model.pomodoroBreak = 10
        model.onPomodoroStart?(model.pomodoroWork, model.pomodoroBreak)
        #expect(started?.0 == 50 && started?.1 == 10)
        model.onPomodoroStop?()
        #expect(stopped)
        // The choice is remembered across launches.
        let again = UsagePanelModel(defaults: defaults)
        #expect(again.pomodoroWork == 50 && again.pomodoroBreak == 10)
    }

    @Test func configDefaultsApplyOnlyUntilTheUserPicks() {
        let (model, defaults) = makeModel("defaults")
        model.setPomodoroDefaults(work: 45, rest: 15)
        #expect(model.pomodoroWork == 45 && model.pomodoroBreak == 15)
        // Not saved as the user's own choice: a new config value still wins next launch.
        let next = UsagePanelModel(defaults: defaults)
        next.setPomodoroDefaults(work: 30, rest: 6)
        #expect(next.pomodoroWork == 30 && next.pomodoroBreak == 6)
        // Once picked in the tab, config no longer overrides it.
        next.pomodoroWork = 20
        let later = UsagePanelModel(defaults: defaults)
        later.setPomodoroDefaults(work: 30, rest: 6)
        #expect(later.pomodoroWork == 20)
    }

    @Test func theControllerFeedsStatusAndLogIntoTheTab() {
        _ = NSApplication.shared
        let name = "com.kairo.tests.pomodoro-tab.controller"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let pet = PetController(library: .load(from: nil), defaults: defaults, atlasDescriptor: nil)
        pet.sound.isMuted = true
        defer { pet.animator.stop(); pet.idle.stop(); pet.fullScreen.stop() }

        let now = Date()
        let status = PomodoroStatus(running: true, phase: "work", endsAt: now.addingTimeInterval(600), remainingSeconds: 600,
                                    workMinutes: 25, breakMinutes: 5, completedWork: 0)
        pet.updatePomodoroPanel(status)
        let done = PomodoroSession(id: "s1", start: now.addingTimeInterval(-1_800), end: now.addingTimeInterval(-300),
                                   plannedMinutes: 25, completed: true)
        pet.updatePomodoroLog([done])
        let tab = pet.panelModel.model(now: now).pomodoro
        #expect(tab?.running?.phase == "work")
        #expect(tab?.today.map(\.id) == ["s1"])
        #expect(tab?.todayCount == 1)

        pet.updatePomodoroPanel(PomodoroStatus(running: false))
        #expect(pet.panelModel.model(now: now).pomodoro?.running == nil)
    }
}
