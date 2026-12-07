// Owner: Bunny / UI lane (t2w). The UI facade Artu 1 wires in AppDelegate.
//
//   let pet = PetController()
//   pet.start()
//   pet.show(event: uiEvent)                    // or pet.show(coreEvent: petCoreEvent)
//   pet.updateUsage(readings, threshold: 90, lastRefresh: date)   // or updateUsage(coreReadings:)
//   pet.onRefreshRequested = { monitor.refreshNow() }             // optional, shows a refresh button
//
// Everything here runs on the main actor. show(event:) is cheap and bounded, so a burst of events
// (e.g. 50 `pet notify` in 2 s) only appends to a capped list and coalesces into one layout pass.
import AppKit

@MainActor
final class PetController {
    let animator: SpriteAnimator
    let petWindow: PetWindow
    let bubbles = BubbleStore()
    let bubbleWindow: BubbleWindow
    let panelModel: UsagePanelModel
    let panelWindow: UsagePanelWindow
    let sound: SoundPlayer

    var onRefreshRequested: (() -> Void)? {
        didSet { panelModel.onRefresh = onRefreshRequested }
    }
    /// Called from the context menu. Default terminates the app.
    var onQuit: () -> Void = { NSApp.terminate(nil) }

    init(library: SpriteLibrary = .load(), sound: SoundPlayer = SoundPlayer(), defaults: UserDefaults = .standard) {
        panelModel = UsagePanelModel(defaults: defaults)
        animator = SpriteAnimator(library: library, fps: 8)
        petWindow = PetWindow(animator: animator, defaults: defaults)
        bubbleWindow = BubbleWindow(store: bubbles)
        panelWindow = UsagePanelWindow(model: panelModel)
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

        let view = petWindow.spriteView
        view.onClick = { [weak self] in self?.togglePanel() }
        view.onDragBegan = { [weak self] in self?.panelWindow.hide() }
        view.onDragEnded = { [weak self] in self?.layoutBubbles() }
        view.menuProvider = { [weak self] in self?.contextMenu() }
    }

    func start() {
        petWindow.show()
        petWindow.addChildWindow(bubbleWindow, ordered: .above)
        bubbleWindow.prewarm()
        animator.start()
        let sources = animator.library.sources.map { "\($0.key.rawValue)=\($0.value)" }.sorted().joined(separator: " ")
        let art = animator.library.skinName ?? PetResources.resourcesDir?.lastPathComponent ?? "none"
        NSLog("AgentPet UI: resources %@; sprites %@; alert sound %@", art, sources, sound.soundName)
        layoutBubbles()
    }

    // MARK: Events

    func show(event: PetUIEvent) {
        bubbles.add(event)
        panelModel.record(event)
        animator.play(event.anim)
        if event.priority == .high { sound.playAlert() }
        // Collapsed Recent keeps the panel height, so only an expanded list needs a re-measure.
        if panelWindow.isVisible && panelModel.recentExpanded { refitPanelSoon() }
    }

    /// Phase 2: config.json "alertSound" (system sound name such as Glass, Ping, Pop, Tink, or "none").
    /// nil or empty keeps the default, Glass.
    func setAlertSound(_ name: String?) {
        sound.setAlertSound(name)
    }

    /// Bridge for PetCore's PetEvent (any Encodable that matches CONTRACTS section 2).
    func show<E: Encodable>(coreEvent: E) {
        do {
            show(event: try PetUIBridge.convert(coreEvent, to: PetUIEvent.self))
        } catch {
            NSLog("AgentPet UI: dropped event that does not match CONTRACTS PetEvent: %@", String(describing: error))
        }
    }

    func play(anim: PetAnimState) {
        animator.play(anim)
    }

    // MARK: Usage

    func updateUsage(_ readings: [PetUsageReading], threshold: Double, lastRefresh: Date?) {
        panelModel.update(readings: readings, threshold: threshold, lastRefresh: lastRefresh)
        if panelWindow.isVisible { refitPanelSoon() }
    }

    /// config.json enabled providers, in config order. The panel builds exactly these cards.
    func setEnabledProviders(_ ids: [String]) {
        panelModel.update(enabledProviders: ids)
        if panelWindow.isVisible { refitPanelSoon() }
    }

    // MARK: History (CONTRACTS v1.4 section 3b)

    /// 7-day per-day history for the panel charts. Combined / per-account placement is decided by
    /// UsageLayout from each series' `attribution`; the caller just passes everything it has.
    func updateHistory(_ series: [PetCostSeries]) {
        panelModel.update(history: series)
        if panelWindow.isVisible { refitPanelSoon() }
    }

    /// Bridge for PetCore's [CostSeries] (any Encodable array matching CONTRACTS section 3b).
    func updateHistory<S: Encodable>(coreSeries: [S]) {
        do {
            updateHistory(try PetUIBridge.convert(coreSeries, to: [PetCostSeries].self))
        } catch {
            NSLog("AgentPet UI: history does not match CONTRACTS CostSeries: %@", String(describing: error))
        }
    }

    /// Same as updateHistory(coreSeries:). Name Artu 1's AppDelegate comment expects.
    func updateCost<S: Encodable>(_ coreSeries: [S]) { updateHistory(coreSeries: coreSeries) }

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
    func updateUsage<R: Encodable>(coreReadings: [R], threshold: Double, lastRefresh: Date?) {
        do {
            updateUsage(try PetUIBridge.convert(coreReadings, to: [PetUsageReading].self),
                        threshold: threshold, lastRefresh: lastRefresh)
        } catch {
            NSLog("AgentPet UI: readings do not match CONTRACTS UsageReading: %@", String(describing: error))
        }
    }

    // MARK: Panel / menu

    func togglePanel() {
        if panelWindow.isVisible {
            panelWindow.hide()
        } else {
            panelWindow.show(near: petWindow.frame)
        }
    }

    func toggleMute() {
        sound.isMuted.toggle()
    }

    private func layoutBubbles() {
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
        menu.addItem(ClosureMenuItem(title: "Quit AgentPet") { [weak self] in self?.onQuit() })
        return menu
    }
}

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
