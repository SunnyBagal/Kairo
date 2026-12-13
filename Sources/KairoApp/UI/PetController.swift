// Owner: Bunny / UI lane (t2w). The UI facade Artu 1 wires in AppDelegate.
//
//   let pet = PetController()
//   pet.start()
//   pet.show(event: uiEvent)                    // or pet.show(coreEvent: petCoreEvent)
//   pet.updateUsage(readings, threshold: 90, lastRefresh: date)   // KairoCore [UsageReading]
//   pet.onRefreshRequested = { monitor.refreshNow() }             // optional, shows a refresh button
//
// Everything here runs on the main actor. show(event:) is cheap and bounded, so a burst of events
// (e.g. 50 `pet notify` in 2 s) only appends to a capped list and coalesces into one layout pass.
import AppKit
import KairoCore
import QuartzCore

@MainActor
final class PetController {
    let animator: SpriteAnimator
    let petWindow: PetWindow
    let bubbles = BubbleStore()
    let bubbleWindow: BubbleWindow
    let panelModel: UsagePanelModel
    let panelWindow: UsagePanelWindow
    let sound: SoundPlayer
    let idle = IdleWatcher()
    let pomodoro = PomodoroModel()
    let pomodoroWindow: PomodoroBadgeWindow
    /// v0.2.1: another app's borderless full-screen window covers the pet's screen (see FullScreenCover.swift).
    let fullScreen = FullScreenCoverWatcher()
    let flight = PetFlightClock()
    /// Whole-body effects (flight trail, roar). See PetStage.swift.
    let stage = PetStage()
    let orb = OrbPlayback()
    var clickGuard = ClickRoarGuard()
    var screenSpaces: () -> [ScreenSpace] = ScreenClamp.liveScreens
    var prefersReducedMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private let orbLayer: CALayer = {
        let layer = CALayer()
        layer.contentsGravity = .resizeAspect
        layer.isHidden = true
        layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
        return layer
    }()

    var onRefreshRequested: (() -> Void)? {
        didSet { panelModel.onRefresh = onRefreshRequested }
    }
    /// Called from the context menu. Default terminates the app.
    var onQuit: () -> Void = { NSApp.terminate(nil) }

    // MARK: v0.1.1 state
    static let hiddenDefaultsKey = "Kairo.petHidden"
    static let pausedUntilDefaultsKey = "Kairo.alertsPausedUntil"
    private let defaults: UserDefaults
    /// The built-in dragon's first idle frame (menu bar glyph, About icon). Never the personal skin.
    let builtInGlyphFrame: CGImage?
    private(set) var menuBar: MenuBarController?
    /// Launch at login (SMAppService, wired by the app). nil = not available.
    var loginItem: LoginItemHooks?
    /// The user's own choice (menu "Hide Pet"), saved. A full-screen cover never changes it.
    private(set) var isPetHidden: Bool
    /// Hidden for any reason: by the user, while another app covers the pet's screen, or at launch while
    /// the configured skin is still loading (so the built-in dragon never flashes up first).
    var isPetOffScreen: Bool { isPetHidden || fullScreen.isCovered || waitingForSkin }
    /// Launch: a skin is configured and has not answered yet.
    private(set) var waitingForSkin = false
    /// While set and in the future, events are recorded in Recent but show no bubble, play no sound and do
    /// not unhide or wake the pet. Saved, so a restart keeps the pause.
    private(set) var alertsPausedUntil: Date?
    private(set) var eventsDuringPause = 0
    private var pauseTimer: Timer?
    var now: () -> Date = Date.init

    /// `<AppSupport>/sprite-atlas.json` (personal skin). Loaded off the main thread after start().
    let atlasDescriptor: URL?
    var atlasTimeout: TimeInterval = SpriteAtlasLoader.defaultTimeout
    /// Blocking atlas read, run off the main thread. Injectable so tests can simulate a hung volume.
    var atlasReader: @Sendable (URL) -> SpriteAtlasResult = SpriteAtlasLoader.loadNow
    /// What `pet status` shows about the art (wrap-up item 1).
    private(set) var spriteStatus: SpriteSkinStatus = .builtin
    var onSpriteStatusChange: ((SpriteSkinStatus) -> Void)?
    private var atlasTask: Task<Void, Never>?

    init(library: SpriteLibrary = .load(), sound: SoundPlayer = SoundPlayer(), defaults: UserDefaults = .standard,
         atlasDescriptor: URL? = PetPaths.default().root.appendingPathComponent("sprite-atlas.json")) {
        self.atlasDescriptor = atlasDescriptor
        self.defaults = defaults
        builtInGlyphFrame = library.frames(for: .idle).first?.image
        isPetHidden = defaults.bool(forKey: Self.hiddenDefaultsKey)
        if let until = defaults.object(forKey: Self.pausedUntilDefaultsKey) as? Date, until > Date() {
            alertsPausedUntil = until
        }
        panelModel = UsagePanelModel(defaults: defaults)
        animator = SpriteAnimator(library: library, fps: 8)
        petWindow = PetWindow(animator: animator, defaults: defaults)
        bubbleWindow = BubbleWindow(store: bubbles)
        panelWindow = UsagePanelWindow(model: panelModel)
        pomodoroWindow = PomodoroBadgeWindow(model: pomodoro)
        self.sound = sound

        panelModel.isMuted = sound.isMuted
        panelModel.soundName = sound.soundName
        panelModel.onToggleMute = { [weak self] in self?.toggleMute() }
        sound.onChange = { [weak self] in
            guard let self else { return }
            self.panelModel.isMuted = self.sound.isMuted
            self.panelModel.soundName = self.sound.soundName
        }

        bubbles.onChange = { [weak self] in self?.layoutBubbles() }
        panelModel.onLayoutChange = { [weak self] in self?.refitPanelSoon() }
        panelModel.onQuit = { [weak self] in self?.onQuit() }
        panelModel.onSettings = { [weak self] in self?.openSettings() }
        panelModel.onSnapshot = { [weak self] in self?.panelWindow.copySnapshot() }

        idle.onSleep = { [weak self] in
            self?.animator.sleepAndHold()
            self?.petWindow.setHoverTracking(false)
            self?.updateFullScreenWatch()
        }
        idle.onWake = { [weak self] in
            guard let self else { return }
            self.updateFullScreenWatch()
            if !self.isPetOffScreen { self.petWindow.setHoverTracking(true) }
            self.animator.wakeUp()
        }
        fullScreen.petDisplay = { [weak self] in self?.petDisplayID() }
        fullScreen.onChange = { [weak self] covered in
            guard let self else { return }
            if !covered { self.releaseHeldEvents() }
            guard !self.isPetHidden, !self.waitingForSkin else { return }
            covered ? self.orderOutPet() : self.orderInPet()
        }
        fullScreen.onSpaceChange = { [weak self] in self?.rejoinStrandedWindows() }

        let view = petWindow.spriteView
        view.onClick = { [weak self] in self?.handleClick() }
        view.onPointerDown = { [weak self] in self?.freezeFlight() }
        view.onDragBegan = { [weak self] in self?.panelWindow.hide() }
        view.onDrop = { [weak self] origin in self?.fly(to: origin) }
        view.onDragEnded = { [weak self] in self?.layoutBubbles() }
        view.menuProvider = { [weak self] in self?.contextMenu() }
        wireMotion()
    }

    func start() {
        let bar = MenuBarController(pet: self, glyphFrame: builtInGlyphFrame)
        bar.install()
        menuBar = bar
        if let until = alertsPausedUntil { schedulePauseEnd(at: until) }
        showPetAtLaunch()
        petWindow.addChildWindow(bubbleWindow, ordered: .above)
        petWindow.addChildWindow(pomodoroWindow, ordered: .above)
        bubbleWindow.prewarm()
        animator.start()
        idle.start()
        updateFullScreenWatch()
        loadAtlas()
        let sources = animator.library.sources.map { "\($0.key.rawValue)=\($0.value)" }.sorted().joined(separator: " ")
        let art = animator.library.skinName ?? PetResources.resourcesDir?.lastPathComponent ?? "none"
        NSLog("Kairo UI: resources %@; sprites %@; alert sound %@", art, sources, sound.soundName)
        layoutBubbles()
    }

    // MARK: Events

    func show(event: PetUIEvent) {
        if alertsArePaused {
            // Paused: keep it in Recent, nothing else (no bubble, sound, wake or unhide).
            panelModel.record(event)
            eventsDuringPause += 1
            return
        }
        // A high-priority alert brings a hidden pet back (but not over another app's full-screen window).
        if isPetHidden && event.priority == .high { showPet() }
        // Alerts and agent events wake a sleeping pet at once (no wake animation, the event anim plays).
        if idle.wakeForEvent() {
            updateFullScreenWatch()
            if !isPetOffScreen { petWindow.setHoverTracking(true) }
            animator.wakeInstantly()
        }
        if fullScreen.isCovered && !isPetHidden {
            // Fully hidden over a full-screen app: no bubble now; it appears when full screen ends.
            heldWhileCovered.append(event)
            if heldWhileCovered.count > Self.maxHeldEvents { heldWhileCovered.removeFirst() }
        } else {
            bubbles.add(event)
        }
        panelModel.record(event)
        // Sunny: every notification roars with the whole body (roar frames + PetStage), not just the mouth.
        // A flight in progress keeps flying; the notification still lands as a bubble.
        if flight.isFlying {
            animator.play(event.anim == .idle ? .idle : .alert)
        } else {
            animator.play(.roar)
            bodyRoar()
        }
        sound.playEvent(type: event.type, priority: event.priority.rawValue)
        // Collapsed Recent keeps the panel height, so only an expanded list needs a re-measure.
        if panelWindow.isVisible && panelModel.recentExpanded { refitPanelSoon() }
    }

    /// Phase 2: config.json "alertSound" (system sound name such as Glass, Ping, Pop, Tink, or "none").
    /// nil or empty keeps the default, Glass.
    func setAlertSound(_ name: String?) {
        sound.setAlertSound(name)
    }

    /// v0.2.2 config "sounds": volume, and sounds per event type, priority or click.
    func setSounds(volume: Double, clips: [String: String]) {
        sound.setSounds(volume: volume, clips: clips)
    }

    /// Bridge for PetCore's PetEvent (any Encodable that matches CONTRACTS section 2).
    func show<E: Encodable>(coreEvent: E) {
        do {
            show(event: try PetUIBridge.convert(coreEvent, to: PetUIEvent.self))
        } catch {
            NSLog("Kairo UI: dropped event that does not match CONTRACTS PetEvent: %@", String(describing: error))
        }
    }

    func play(anim: PetAnimState) {
        animator.play(anim)
    }

    // MARK: Usage

    func updateUsage(_ readings: [UsageReading], threshold: Double, lastRefresh: Date?) {
        panelModel.update(readings: readings, threshold: threshold, lastRefresh: lastRefresh)
        if panelWindow.isVisible { refitPanelSoon() }
    }

    // MARK: v0.1.1: show / hide, panel from the menu bar, pause alerts

    /// Hides the pet (and its bubbles and badge). Monitoring, alerts and the socket keep running.
    func hidePet() {
        isPetHidden = true
        defaults.set(true, forKey: Self.hiddenDefaultsKey)
        updateFullScreenWatch()
        orderOutPet()
    }

    func showPet() {
        isPetHidden = false
        defaults.set(false, forKey: Self.hiddenDefaultsKey)
        updateFullScreenWatch()  // checks at once: showing it over a full-screen video keeps it away
        if !fullScreen.isCovered && !waitingForSkin { orderInPet() }
    }

    /// The one path that takes the pet off screen: the menu's Hide Pet, and a full-screen cover.
    private func orderOutPet() {
        stage.cancel()
        panelWindow.hide()
        petWindow.spriteView.destinationMarker.hideMarker()
        petWindow.setHoverTracking(false)
        bubbleWindow.orderOut(nil)
        pomodoroWindow.orderOut(nil)
        petWindow.orderOut(nil)
    }

    /// Puts the pet back where it was (its frame never changes while it is off screen).
    private func orderInPet() {
        petWindow.show()
        if animator.isSleeping { petWindow.setHoverTracking(false) }
        layoutBubbles()
        if pomodoro.state != nil { layoutPomodoro() }
        rejoinAllSpacesSoon()
    }

    /// Every window that belongs on all desktop Spaces.
    var allSpacesWindows: [NSWindow] { [petWindow, bubbleWindow, pomodoroWindow, stage.panel, panelWindow] }

    private var rejoinTask: Task<Void, Never>?

    /// A full-screen Space may have pinned the windows to one desktop. Waits until the pet is back on screen: the
    /// window server can ignore a rejoin that comes right with the order-in.
    private func rejoinAllSpacesSoon() {
        rejoinTask?.cancel()
        rejoinTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self, !self.isPetOffScreen else { return }
            for window in self.allSpacesWindows { window.rejoinAllSpaces() }
        }
    }

    /// After a Space change the pet must be on the new Space. If it was left behind, put every window back on all.
    private func rejoinStrandedWindows() {
        guard !isPetOffScreen, petWindow.isVisible, !petWindow.isOnActiveSpace else { return }
        for window in allSpacesWindows { window.rejoinAllSpaces() }
    }

    /// Events that arrived while a full-screen cover was up; shown as bubbles once it ends (oldest dropped).
    private(set) var heldWhileCovered: [PetUIEvent] = []
    static let maxHeldEvents = 20

    private func releaseHeldEvents() {
        let held = heldWhileCovered
        heldWhileCovered.removeAll()
        for event in held { bubbles.add(event) }
    }

    /// While the user shows the pet, the cover watcher listens for app/Space/screen changes (free), and polls
    /// every 2 s only while the pet is awake. Hiding from the menu stops it and forgets a cover, so a later
    /// Show Pet starts from a fresh check.
    private func updateFullScreenWatch() {
        if isPetHidden { fullScreen.stop(); fullScreen.reset(); return }
        fullScreen.configure(observe: true, poll: !idle.isAsleep)
    }

    /// The pet's display. Works while the window is ordered out (frame only).
    private func petDisplayID() -> CGDirectDisplayID? {
        let f = petWindow.frame
        let center = NSPoint(x: f.midX, y: f.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(center) }
            ?? NSScreen.screens.max { $0.frame.intersection(f).area < $1.frame.intersection(f).area }
        return screen.flatMap(FullScreenCoverWatcher.displayID(of:))
    }

    /// Opens the usage panel next to the pet, or under the menu bar item while the pet is off screen.
    func openPanel() {
        let anchor = isPetOffScreen ? (menuBar?.buttonScreenRect ?? petWindow.frame) : petWindow.frame
        panelWindow.show(near: anchor)
    }

    var alertsArePaused: Bool {
        guard let until = alertsPausedUntil else { return false }
        return until > now()
    }

    func pauseAlerts(for seconds: TimeInterval) {
        let until = now().addingTimeInterval(seconds)
        alertsPausedUntil = until
        eventsDuringPause = 0
        defaults.set(until, forKey: Self.pausedUntilDefaultsKey)
        schedulePauseEnd(at: until)
    }

    /// Ends the pause (menu or timer). If anything arrived meanwhile, one quiet bubble says so.
    func resumeAlerts() {
        pauseTimer?.invalidate()
        pauseTimer = nil
        alertsPausedUntil = nil
        defaults.removeObject(forKey: Self.pausedUntilDefaultsKey)
        let n = eventsDuringPause
        eventsDuringPause = 0
        if n > 0 {
            show(event: PetUIEvent(type: "notify", source: "kairo", title: "Alerts resumed",
                                   body: "\(n) \(n == 1 ? "event" : "events") arrived while paused. See Recent in the panel.",
                                   anim: .idle, priority: .low, ttlSeconds: 600))
        }
    }

    private func schedulePauseEnd(at until: Date) {
        pauseTimer?.invalidate()
        let t = Timer(fire: until, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.resumeAlerts() }
        }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        pauseTimer = t
    }

    // MARK: Sprite atlas (never blocks launch)

    /// With a skin configured, the pet appears only once the skin answers (loaded, failed or timed out),
    /// so Sunny's skin is the first thing on screen, never the built-in dragon.
    func showPetAtLaunch() {
        if let d = atlasDescriptor, FileManager.default.fileExists(atPath: d.path) {
            waitingForSkin = true
            return
        }
        if !isPetHidden { petWindow.show() }
    }

    private func endSkinWait() {
        guard waitingForSkin else { return }
        waitingForSkin = false
        if !isPetHidden && !fullScreen.isCovered { orderInPet() }
    }

    /// The built-in dragon is already showing. Load the configured atlas in the background and swap
    /// only if it loads within `atlasTimeout`; otherwise keep the built-in dragon and record why.
    func loadAtlas() {
        guard atlasTask == nil, let descriptor = atlasDescriptor else { return }
        setSpriteStatus(.loading)
        let timeout = atlasTimeout, reader = atlasReader
        let late: @Sendable (SpriteAtlasResult) -> Void = { [weak self] result in
            Task { @MainActor in self?.applyLateAtlas(result) }
        }
        atlasTask = Task { @MainActor [weak self] in
            let result = await SpriteAtlasLoader.load(descriptor: descriptor, timeout: timeout, read: reader, late: late)
            self?.applyAtlas(result)
        }
    }

    /// The read finished after the timeout. A loaded skin still replaces the built-in dragon.
    private func applyLateAtlas(_ result: SpriteAtlasResult) {
        guard case .loaded = result, spriteStatus.state == .timedOut else { return }
        NSLog("Kairo UI: sprites: the atlas arrived after the timeout; switching to it")
        applyAtlas(result)
        onLateAtlas?()
    }
    /// Tests: called after a late skin is applied.
    var onLateAtlas: (() -> Void)?

    /// Waits for the background atlas load (tests).
    func atlasLoadFinished() async { await atlasTask?.value }

    private func applyAtlas(_ result: SpriteAtlasResult) {
        switch result {
        case .notConfigured:
            setSpriteStatus(.builtin)
        case .loaded(let name, let frames):
            animator.reload(.atlas(name: name, frames: frames))
            petWindow.spriteView.updateSkinLabels()
            layoutBubbles()
            setSpriteStatus(.loaded(name))
        case .failed(let reason):
            setSpriteStatus(.failed(reason))
        case .timedOut:
            setSpriteStatus(.timedOut(atlasTimeout))
        }
        NSLog("Kairo UI: sprites: %@", spriteStatus.line)
        endSkinWait()
    }

    private func setSpriteStatus(_ s: SpriteSkinStatus) {
        guard spriteStatus != s else { return }
        spriteStatus = s
        onSpriteStatusChange?(s)
    }

    // MARK: Phase 3

    /// config.json `idle.minutes` (default 10; 0 disables sleeping).
    func setIdleMinutes(_ minutes: Double) {
        idle.idleMinutes = minutes
    }

    /// Running pomodoro (phase + end time), or nil when stopped. The badge counts down on its own.
    func updatePomodoro(_ state: PetPomodoroUIState?) {
        guard pomodoro.state != state else { return }
        pomodoro.state = state
        layoutPomodoro()
    }

    /// Bridge for PetCore's pomodoro state: any Encodable with {phase, endsAt}, or nil.
    func updatePomodoro<S: Encodable>(core: S?) {
        guard let core else { return updatePomodoro(nil) }
        // v1.6 PomodoroStatus: {running, phase, endsAt, ...}. Not running, or no end time = stopped.
        if let p = try? PetUIBridge.convert(core, to: PomodoroRunningProbe.self), p.running == false || p.endsAt == nil {
            return updatePomodoro(nil)
        }
        do { updatePomodoro(try PetUIBridge.convert(core, to: PetPomodoroUIState.self)) } catch {
            NSLog("Kairo UI: pomodoro state does not match {phase, endsAt}: %@", String(describing: error))
        }
    }

    /// Clicking the badge. The app stops the timer in PetCore and then calls updatePomodoro(nil).
    var onPomodoroStop: (() -> Void)? {
        get { pomodoro.onStop }
        set {
            pomodoro.onStop = newValue
            panelModel.onPomodoroStop = newValue  // v0.2.3: the Pomodoro tab's Stop button
        }
    }

    /// v0.2.3: the Pomodoro tab's Start button (focus and break minutes the user picked).
    var onPomodoroStart: ((Int, Int) -> Void)? {
        get { panelModel.onPomodoroStart }
        set { panelModel.onPomodoroStart = newValue }
    }

    /// v0.2.3: the timer as the Pomodoro tab shows it (nil = stopped). The badge keeps using `updatePomodoro`.
    func updatePomodoroPanel(_ status: PomodoroStatus?) {
        let st = status?.running == true ? status : nil
        guard panelModel.pomodoroStatus != st else { return }
        panelModel.pomodoroStatus = st
        if panelWindow.isVisible && panelModel.selectedTab == "pomodoro" { refitPanelSoon() }
    }

    /// v0.2.3: the focus log (the Pomodoro tab's chart and list).
    func updatePomodoroLog(_ sessions: [PomodoroSession]) {
        guard panelModel.pomodoroSessions != sessions else { return }
        panelModel.pomodoroSessions = sessions
        if panelWindow.isVisible && panelModel.selectedTab == "pomodoro" { refitPanelSoon() }
    }

    /// config.json pomodoro lengths, the tab's starting values until the user picks their own.
    func setPomodoroDefaults(work: Int, rest: Int) { panelModel.setPomodoroDefaults(work: work, rest: rest) }

    /// Next calendar event within 12 h for the panel's top line, or nil to hide it.
    func updateNextEvent(_ event: PetCalendarUIEvent?) {
        guard panelModel.nextEvent != event else { return }
        panelModel.nextEvent = event
        if panelWindow.isVisible { refitPanelSoon() }
    }

    /// Bridge for PetCore's next event: any Encodable with {title, startsAt, endsAt?}, or nil.
    func updateNextEvent<E: Encodable>(core: E?) {
        guard let core else { return updateNextEvent(nil) }
        do { updateNextEvent(try PetUIBridge.convert(core, to: PetCalendarUIEvent.self)) } catch {
            NSLog("Kairo UI: next event does not match {title, startsAt}: %@", String(describing: error))
        }
    }

    private func layoutPomodoro() {
        if isPetOffScreen { pomodoroWindow.orderOut(nil); return }
        pomodoroWindow.anchor = spriteScreenRect()
        pomodoroWindow.layoutNow()
    }

    /// config.json enabled providers, in config order. The panel builds exactly these cards.
    func setEnabledProviders(_ ids: [String]) {
        panelModel.update(enabledProviders: ids)
        if panelWindow.isVisible { refitPanelSoon() }
    }

    // MARK: History (CONTRACTS v1.4 section 3b)

    /// 7-day per-day history for the panel charts. Combined / per-account placement is decided by
    /// UsageLayout from each series' `attribution`; the caller just passes everything it has.
    /// 30-day history for the panel (CONTRACTS v1.8). Placement (per account, combined, unattributed) is
    /// decided by KairoCore's PanelBuilder from each series' attribution.
    func updateHistory(_ series: [CostSeries]) {
        panelModel.update(history: series)
        if panelWindow.isVisible { refitPanelSoon() }
    }

    /// Name AppDelegate uses.
    func updateCost(_ series: [CostSeries]) { updateHistory(series) }

    /// v1.8 Calendar tab (month grid, today, next 7 days).
    func updateCalendarTab(_ tab: CalendarTab) {
        guard panelModel.calendarTab != tab else { return }
        panelModel.calendarTab = tab
        if panelWindow.isVisible && panelModel.selectedTab == "calendar" { refitPanelSoon() }
    }

    /// Footer "Settings" (⌘,): opens config.json in the default editor (created with defaults if missing).
    func openSettings() {
        let paths = PetPaths.default()
        _ = PetConfig.load(paths: paths)
        NSWorkspace.shared.open(paths.configURL)
    }

    private var refitPending = false
    /// Coalesced: a burst of events while the panel is open causes one re-measure.
    private func refitPanelSoon() {
        guard !refitPending else { return }
        refitPending = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refitPending = false
                self.panelWindow.refit(anchor: self.petWindow.frame)
            }
        }
    }

    /// Bridge for PetCore's [UsageReading] (any Encodable array that matches CONTRACTS section 3).
    /// Name AppDelegate uses.
    func updateUsage(coreReadings: [UsageReading], threshold: Double, lastRefresh: Date?) {
        updateUsage(coreReadings, threshold: threshold, lastRefresh: lastRefresh)
    }

    // MARK: Panel / menu

    func togglePanel() {
        if panelWindow.isVisible {
            panelWindow.hide()
        } else {
            openPanel()
        }
    }

    /// Click roars once and opens the panel when the orb flares. Closing an open panel does not roar.
    /// A second click while the orb is running is ignored.
    func handleClick() {
        idle.wake(byEvent: false)
        if clickGuard.running { return }
        if panelWindow.isVisible {
            panelWindow.hide()
            return
        }
        let script = clickGuard.claim(panelOpen: false, reducedMotion: prefersReducedMotion())
        guard script.roars else { return }
        animator.play(.roar)
        bodyRoar()
        sound.playClick()
        orb.start(script)
    }

    /// A new drag starts from wherever the in-flight pet is. The position is saved only when a flight lands.
    func freezeFlight() {
        if let point = flight.current {
            petWindow.setFrameOrigin(point)
        }
        if flight.isFlying {
            flight.cancel()
            animator.endTravel()
            stage.cancel()
        }
    }

    func fly(to proposed: NSPoint) {
        let from = petWindow.frame.origin
        let clamped = ScreenClamp.origin(proposed, size: petWindow.frame.size, screens: screenSpaces())
        let plan = TravelPlan.make(from: from, to: clamped, reducedMotion: prefersReducedMotion())
        if plan.duration > 0 { animator.beginTravel(plan.direction) }
        if plan.duration > 0 && !isPetOffScreen {
            stage.beginFlight(plan, size: petWindow.frame.size, image: animator.currentFrame?.image,
                              scale: petWindow.backingScaleFactor, below: petWindow)
            setRealSpriteVisible(false)
        }
        flight.start(plan)
    }

    private func wireMotion() {
        flight.onSample = { [weak self] point, landed in
            guard let self else { return }
            self.petWindow.setFrameOrigin(point)
            if let pose = self.flight.currentPose { self.stage.updateFlight(pose) }
            if landed { self.stage.land(at: point) }
            if landed {
                self.animator.endTravel()
                self.petWindow.savePosition()
                self.layoutBubbles()
            }
        }
        orb.onBeat = { [weak self] beat in self?.showOrb(beat) }
        stage.onFinish = { [weak self] in self?.setRealSpriteVisible(true) }
        animator.onRender = { [weak self] image in self?.stage.updateContents(image) }
        orb.onReveal = { [weak self] in
            // The usage panel joins full-screen Spaces. Leave it closed while the pet is covered.
            guard let self, !self.isPetOffScreen else { return }
            self.openPanel()
        }
        orb.onFinish = { [weak self] in
            self?.clickGuard.finish()
            self?.hideOrb()
        }
    }

    /// The whole-body roar (click and notifications). Skipped while off screen, flying or with Reduce Motion.
    func bodyRoar() {
        guard !isPetOffScreen, !flight.isFlying, !prefersReducedMotion(), petWindow.isVisible else { return }
        let frame = animator.currentFrame
        let head = (frame ?? animator.library.frames(for: .idle).first)?.head ?? (point: CGPoint(x: 0.5, y: 0.7), facesLeft: true)
        stage.roar(frame: petWindow.frame, image: frame?.image, scale: petWindow.backingScaleFactor,
                   head: head.point, facesLeft: head.facesLeft, below: petWindow)
        setRealSpriteVisible(false)
    }

    /// The real sprite turns transparent while PetStage draws it; hit testing and bubbles are unaffected.
    private func setRealSpriteVisible(_ visible: Bool) {
        animator.setOffloadPaused(!visible)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        animator.layer.opacity = visible ? 1 : 0
        CATransaction.commit()
    }

    private func showOrb(_ beat: OrbBeat) {
        let host = petWindow.spriteView
        if orbLayer.superlayer == nil, let layer = host.layer {
            orbLayer.frame = host.bounds
            orbLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            layer.addSublayer(orbLayer)
        }
        orbLayer.contents = EnergyOrb.image(for: beat)
        orbLayer.isHidden = false
    }

    private func hideOrb() {
        orbLayer.isHidden = true
        orbLayer.contents = nil
    }

    func toggleMute() {
        sound.isMuted.toggle()
    }

    private func layoutBubbles() {
        if isPetOffScreen { bubbleWindow.orderOut(nil); return }
        if pomodoro.state != nil { layoutPomodoro() }
        bubbleWindow.anchor = spriteScreenRect()
        bubbleWindow.setNeedsLayout()
    }

    /// The first idle frame's opaque bounds on screen, including any letterboxing of the atlas cell.
    private func spriteScreenRect() -> NSRect {
        guard let frame = animator.library.frames(for: .idle).first, let unit = frame.opaqueUnitBounds else {
            return petWindow.frame
        }
        let view = petWindow.spriteView
        let rect = view.imageRect(for: frame.image)
        let opaqueRect = NSRect(x: rect.minX + unit.minX * rect.width, y: rect.minY + unit.minY * rect.height,
                                width: unit.width * rect.width, height: unit.height * rect.height)
        return petWindow.convertToScreen(view.convert(opaqueRect, to: nil))
    }

    /// The pet's right-click menu (tests).
    func contextMenuForTest() -> NSMenu { contextMenu() }

    private func contextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: panelWindow.isVisible ? "Hide Usage" : "Show Usage") { [weak self] in self?.togglePanel() })
        if onRefreshRequested != nil {
            menu.addItem(ClosureMenuItem(title: "Refresh Usage") { [weak self] in self?.onRefreshRequested?() })
        }
        let mute = ClosureMenuItem(title: "Mute Alert Sound") { [weak self] in self?.toggleMute() }
        mute.state = sound.isMuted ? .on : .off
        menu.addItem(mute)
        if !bubbles.items.isEmpty {
            menu.addItem(ClosureMenuItem(title: "Clear Bubbles") { [weak self] in self?.bubbles.dismissAll() })
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Hide Pet") { [weak self] in self?.hidePet() })
        menu.addItem(ClosureMenuItem(title: "Quit Kairo") { [weak self] in self?.onQuit() })
        return menu
    }
}

/// v1.6 PomodoroStatus fields that decide "stopped" (running false, or no end time).
private struct PomodoroRunningProbe: Decodable { var running: Bool?; var endsAt: Date? }

/// NSMenuItem that runs a closure, so the menu needs no responder-chain selectors.
@MainActor
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func run() { handler() }
}

private extension NSRect {
    var area: CGFloat { isNull ? 0 : width * height }
}
