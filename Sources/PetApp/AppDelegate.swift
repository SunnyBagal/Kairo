import AppKit
import PetCore

/// Artu 1 wiring (CONTRACTS.md section 8):
///   PetServer (socket) -> EventBus -> PetController (Bunny's UI)
///   UsageMonitor (timer + manual) -> readings -> panel; alert batch -> one usage.alert PetEvent -> EventBus
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let paths = PetPaths.default()
    private let startedAt = Date()
    private let bus = EventBus()
    private var monitor: UsageMonitor!
    private var server: PetServer?
    private var ui: PetController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)  // no Dock icon (LSUIElement behaviour without a bundle)
        try? paths.ensureDirectory()

        ui = PetController()
        let (config, _) = PetConfig.load(paths: paths)
        if let sound = config.alertSound { ui.setAlertSound(sound) }
        monitor = UsageMonitor(paths: paths)

        // Bus -> UI.
        // UI work is queued, so the socket ack (dedupe decision only) stays well inside 200 ms.
        bus.subscribe { [weak self] message in
            guard case .event(let e) = message else { return }
            Task { @MainActor in self?.ui.show(coreEvent: e) }
        }

        // Monitor -> bus. Alerts arrive only on the final update of a refresh, after state is saved.
        let bus = self.bus
        let ui = self.ui!
        Task {
            await monitor.setOnUpdate { update in
                await MainActor.run {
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

        // Manual refresh from the panel.
        let monitor = self.monitor!
        ui.onRefreshRequested = { Task { await monitor.refresh() } }

        startServer()
        ui.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        server?.stop()
        let monitor = self.monitor
        Task { await monitor?.stop() }
    }

    private func startServer() {
        let bus = self.bus
        let monitor = self.monitor!
        let startedAt = self.startedAt
        let server = PetServer(path: paths.socketURL.path) { request in
            switch request.op {
            case .ping:
                return WireAck(ok: true, op: .ping)
            case .status:
                return WireAck(ok: true, op: .status, status: await monitor.status(startedAt: startedAt))
            case .usage:
                return WireAck(ok: true, op: .usage, readings: await monitor.readings)
            case .event:
                guard let raw = request.event else { return .failure("bad request: missing event") }
                switch raw.normalized() {
                case .failure(let err):
                    return .failure("bad request: \(err)")
                case .success(let e):
                    let accepted = await MainActor.run { bus.post(e) }
                    return WireAck(ok: true, op: .event, id: e.id, duplicate: !accepted)
                }
            }
        }
        do {
            try server.start()
            self.server = server
        } catch SocketError.alreadyRunning {
            NSLog("AgentPet: another instance is already running; quitting")
            NSApp.terminate(nil)
        } catch {
            // The pet still works without the socket; producers fall back to macOS notifications.
            NSLog("AgentPet: socket unavailable: %@", String(describing: error))
        }
    }
}
