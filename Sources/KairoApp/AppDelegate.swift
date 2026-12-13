import AppKit
import KairoCore
import ServiceManagement

/// Artu 1 wiring (CONTRACTS.md section 8):
///   PetServer (socket) -> EventBus -> PetController (Bunny's UI)
///   UsageMonitor (timer + manual) -> readings -> panel; alert batch -> one usage.alert PetEvent -> EventBus
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let paths = PetPaths.default()
    private let startedAt = Date()
    private let bus = EventBus()
    private var monitor: UsageMonitor!
    private var costMonitor: CostMonitor!
    private var pomodoro: PomodoroMonitor!
    private var calendar: NextEventMonitor!
    private var server: PetServer?
    private var ui: PetController!
    /// Held for the app's lifetime (single instance).
    private var instanceLock: InstanceLock?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)  // no Dock icon (LSUIElement behaviour without a bundle)
        // v0.1.2 rename: copy AgentPet's data once, before anything reads the paths (CONTRACTS section 13).
        let migration = LegacyMigration.runAtLaunch()
        if case .notNeeded = migration {} else { NSLog("Kairo: AgentPet data migration: %@", String(describing: migration)) }
        try? paths.ensureDirectory()
        // Single instance (v1.8): an exclusive lock on <data>/kairo.lock decides who owns the socket. A second launch
        // asks the running one to show the pet and opens its panel, then quits quietly.
        guard let lock = InstanceLock.acquire(paths: paths) else {
            for _ in 0..<10 {  // the owner may still be starting its socket
                if (try? PetClient.send(WireRequest(op: .show), socketPath: paths.socketURL.path))?.ok == true { break }
                Thread.sleep(forTimeInterval: 0.2)
            }
            NSLog("Kairo: already running; asked it to show the pet")
            NSApp.terminate(nil)
            return
        }
        instanceLock = lock

        ui = PetController()
        let (config, _) = PetConfig.load(paths: paths)
        if let sound = config.alertSound { ui.setAlertSound(sound) }
        ui.setSounds(volume: config.sounds.volume, clips: config.sounds.clips)
        ui.setEnabledProviders(config.enabledProviders.map(\.id))
        ui.setIdleMinutes(Double(config.idle.minutes))
        ui.setPomodoroDefaults(work: config.pomodoro.work, rest: config.pomodoro.rest)
        monitor = UsageMonitor(paths: paths, expected: UsageMonitor.claudeDirAccounts)
        costMonitor = CostMonitor(paths: paths)
        pomodoro = PomodoroMonitor(paths: paths)
        calendar = NextEventMonitor(paths: paths)

        // Bus -> UI.
        // UI work is queued, so the socket ack (dedupe decision only) stays well inside 200 ms.
        bus.subscribe { [weak self] message in
            guard case .event(let e) = message else { return }
            Task { @MainActor in self?.ui.show(coreEvent: e) }
        }

        // Monitor -> bus. Alerts arrive only on the final update of a refresh, after state is saved.
        let bus = self.bus
        let ui = self.ui!
        let paths = self.paths
        Task {
            await monitor.setOnUpdate { update in
                // config.json is re-read on every refresh, so the enabled list can change without a restart.
                let cfg = PetConfig.load(paths: paths, createIfMissing: false).0
                let enabled = cfg.enabledProviders.map(\.id)
                await MainActor.run {
                    ui.setEnabledProviders(enabled)
                    ui.setIdleMinutes(Double(cfg.idle.minutes))
                    ui.updateUsage(coreReadings: update.readings, threshold: update.threshold, lastRefresh: update.lastRefresh)
                    if let alert = update.alertEvent { bus.post(alert) }
                }
            }
            // Cached (stale) readings first so the panel is never empty, then the periodic loop.
            let snap = await monitor.snapshot()
            await MainActor.run {
                ui.updateUsage(coreReadings: snap.readings, threshold: snap.threshold, lastRefresh: snap.lastRefresh)
            }
            await monitor.start()
        }

        // Cost history: its own 15-minute loop (log scans), never in the usage refresh path.
        // Saved history (cost.json) first so the charts are never empty, then the loop.
        let costMonitor = self.costMonitor!
        Task {
            await costMonitor.setOnUpdate { series in
                await MainActor.run { ui.updateCost(series) }
            }
            let saved = await costMonitor.series
            await MainActor.run { ui.updateCost(saved) }
            await costMonitor.start()
        }

        // Pomodoro (resumes a saved timer) and calendar reminders: their events go through the bus like socket events,
        // so dedupe and the UI's sound rules apply (priority high -> alert sound, never roar).
        let pomodoro = self.pomodoro!
        let calendar = self.calendar!
        Task {
            await pomodoro.setOnEvent { e in _ = await MainActor.run { bus.post(e) } }
            await pomodoro.setOnChange { st in
                await MainActor.run {
                    if st.running { ui.updatePomodoro(core: st) } else { ui.updatePomodoro(core: nil as PomodoroStatus?) }
                    ui.updatePomodoroPanel(st)
                }
            }
            await pomodoro.setOnLog { sessions in await MainActor.run { ui.updatePomodoroLog(sessions) } }
            let resumed = await pomodoro.status()  // a timer saved before a restart
            let log = await pomodoro.sessions
            await MainActor.run {
                if resumed.running { ui.updatePomodoro(core: resumed) }
                ui.updatePomodoroPanel(resumed)
                ui.updatePomodoroLog(log)
            }
            await pomodoro.startLoop()
            await calendar.setOnEvent { e in _ = await MainActor.run { bus.post(e) } }
            await calendar.setOnNext { next in
                await MainActor.run {
                    if let next { ui.updateNextEvent(core: next) } else { ui.updateNextEvent(core: nil as NextEventSummary?) }
                }
            }
            await calendar.setOnTab { tab in await MainActor.run { ui.updateCalendarTab(tab) } }
            await calendar.start()
        }
        ui.onPomodoroStop = { Task { _ = await pomodoro.stop() } }
        ui.onPomodoroStart = { work, rest in Task { _ = await pomodoro.start(work: work, rest: rest) } }

        // Manual refresh from the panel.
        let monitor = self.monitor!
        ui.onRefreshRequested = { Task { await monitor.refresh() } }

        ui.loginItem = LoginItem.hooks()

        startServer()
        ui.start()
    }

    /// Launching the app again (Spotlight, Finder, `open`) while it runs: LaunchServices sends reopen, not a new process.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        ui?.showPet()
        ui?.openPanel()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        server?.stop()
        let monitor = self.monitor
        let costMonitor = self.costMonitor
        let pomodoro = self.pomodoro
        let calendar = self.calendar
        Task { await monitor?.stop(); await costMonitor?.stop(); await pomodoro?.stopLoop(); await calendar?.stop() }
    }

    private func startServer() {
        let bus = self.bus
        let eventLog = EventLog(url: paths.logURL)
        let monitor = self.monitor!
        let costMonitor = self.costMonitor!
        let pomodoro = self.pomodoro!
        let calendar = self.calendar!
        let paths = self.paths
        let ui = self.ui!
        let startedAt = self.startedAt
        let server = PetServer(path: paths.socketURL.path) { request in
            switch request.op {
            case .ping:
                return WireAck(ok: true, op: .ping)
            case .show:
                await MainActor.run { ui.showPet(); ui.openPanel() }
                return WireAck(ok: true, op: .show)
            case .status:
                var st = await monitor.status(startedAt: startedAt)
                let skin = await MainActor.run { ui.spriteStatus }
                st.sprites = try? PetUIBridge.convert(skin, to: SpriteStatus.self)
                return WireAck(ok: true, op: .status, status: st)
            case .usage:
                return WireAck(ok: true, op: .usage, readings: await monitor.readings)
            case .pomodoro:
                guard let cmd = request.pomodoro else { return .failure("bad request: missing pomodoro") }
                let st: PomodoroStatus
                switch cmd.action {
                case .start:
                    let cfg = PetConfig.load(paths: paths, createIfMissing: false).0.pomodoro
                    st = await pomodoro.start(work: cmd.workMinutes ?? cfg.work, rest: cmd.breakMinutes ?? cfg.rest)
                case .stop:
                    st = await pomodoro.stop()
                case .status:
                    st = await pomodoro.status()
                }
                return WireAck(ok: true, op: .pomodoro, pomodoro: st)
            case .calendar:
                // v0.2.3: never event titles or times over the socket (see CalendarStatus.redactedForSocket).
                return WireAck(ok: true, op: .calendar, calendar: await calendar.status().redactedForSocket())
            case .panel:
                // v1.8: the same model the panel renders. v0.2.3: without calendar events (titles, times), which
                // must not leave the app through the socket; the panel itself still shows them.
                let cfg = PetConfig.load(paths: paths, createIfMissing: false).0
                let model = PanelBuilder.build(readings: await monitor.readings, history: await costMonitor.series,
                                               enabled: cfg.enabledProviders.map(\.id),
                                               calendar: await calendar.calendarTab()?.redactedForSocket(), now: Date())
                return WireAck(ok: true, op: .panel, panel: model)
            case .stats:
                return WireAck(ok: true, op: .stats,
                               stats: AppStats.collect(startedAt: startedAt, lastUsageScan: await monitor.lastScanSeconds,
                                                       lastCostScan: await costMonitor.lastScanSeconds))
            case .cost:
                return WireAck(ok: true, op: .cost, cost: await costMonitor.series,
                               costRefreshedAt: await costMonitor.lastRefresh)
            case .event:
                guard let raw = request.event else { return .failure("bad request: missing event") }
                switch raw.normalized() {
                case .failure(let err):
                    return .failure("bad request: \(err)")
                case .success(let e):
                    let accepted = await MainActor.run { bus.post(e) }
                    eventLog.append(e, duplicate: !accepted)
                    return WireAck(ok: true, op: .event, id: e.id, duplicate: !accepted)
                }
            }
        }
        do {
            try server.start()
            self.server = server
        } catch SocketError.alreadyRunning {
            NSLog("Kairo: another instance is already running; quitting")
            NSApp.terminate(nil)
        } catch {
            // The pet still works without the socket; producers fall back to macOS notifications.
            NSLog("Kairo: socket unavailable: %@", String(describing: error))
        }
    }
}

/// CONTRACTS section 6 `logs/kairo.log`: one line per accepted socket event. Metadata only (no title, no
/// body), 0600, rotated at 1 MB to kairo.log.1.
final class EventLog: @unchecked Sendable {
    private let url: URL
    private let queue = DispatchQueue(label: "Kairo.eventlog")

    init(url: URL) { self.url = url }

    func append(_ e: PetEvent, duplicate: Bool) {
        let line = "\(ISO8601.string(Date())) event id=\(e.id) source=\(e.source) type=\(e.type) anim=\(e.anim.rawValue) priority=\(e.priority.rawValue) duplicate=\(duplicate)\n"
        queue.async { [url] in
            let fm = FileManager.default
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 1_000_000 {
                let old = url.appendingPathExtension("1")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: url, to: old)
            }
            if !fm.fileExists(atPath: url.path) {
                fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            if let h = FileHandle(forWritingAtPath: url.path) {
                h.seekToEndOfFile()
                h.write(Data(line.utf8))
                try? h.close()
            }
        }
    }
}

/// Launch at Login (v0.1.1) through SMAppService.mainApp. Off by default; only the user turns it on (menu bar item).
/// Works only from Kairo.app: the bare .build binary has no bundle id.
enum LoginItem {
    static var unavailableReason: String? {
        Bundle.main.bundleIdentifier == nil || Bundle.main.bundleURL.pathExtension != "app" ? "Only in Kairo.app" : nil
    }

    @MainActor
    static func hooks() -> LoginItemHooks {
        LoginItemHooks(
            isEnabled: { unavailableReason == nil && SMAppService.mainApp.status == .enabled },
            setEnabled: { on in
                guard unavailableReason == nil else { return }
                do {
                    if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                } catch {
                    NSLog("Kairo: launch at login %@ failed: %@", on ? "on" : "off", String(describing: error))
                }
                if on, SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            },
            unavailableReason: { unavailableReason })
    }
}
