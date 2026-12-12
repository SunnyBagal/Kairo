import Foundation
import KairoCore

// `kairo` (alias `pet` for one release) never blocks its caller: 500 ms connect timeout, 1 s per exchange, exit code ALWAYS 0.
// CONTRACTS.md section 5.

// Test hook: with KAIRO_TIMING_FILE set, write this process's own runtime (main start to exit, in ms) there at exit.
// Lets tests time the CLI itself, without process spawn or dyld load on a busy machine.
let cliStart = DispatchTime.now().uptimeNanoseconds
if KairoEnv.value("TIMING_FILE") != nil {
    atexit {
        guard let path = KairoEnv.value("TIMING_FILE") else { return }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - cliStart) / 1_000_000
        try? String(format: "%.1f", ms).write(toFile: path, atomically: true, encoding: .utf8)
    }
}

let help = """
usage:
  kairo notify --title TEXT [--body TEXT] [--source claude|codex|github|railway|usage|cli] [--type TYPE] [--anim ANIM]
             [--priority low|normal|high] [--dedupe-key KEY] [--ttl SECONDS] [--id UUID]
  kairo status [--json]
  kairo usage --json
  kairo cost [--json]
  kairo pomodoro start [WORK] [BREAK]   minutes; also work=50 break=10; defaults from config.json (25 / 5)
  kairo pomodoro stop
  kairo pomodoro status [--json]
  kairo calendar [--json]               calendar access and the next events (12 h)
  kairo panel --json                    the tabbed panel's model (v1.8; app must be running)
  kairo stats [--json]                  memory, CPU, codexbar runs, scan times, live child processes
  kairo --help

anim: idle|alert|roar|celebrate|sleep|wake. If Kairo is not running, notify falls back to a macOS notification.
`pet` is an alias of `kairo` for one release (v0.1.2).
"""

func stderr(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }

func parseFlags(_ args: ArraySlice<String>) -> [String: String] {
    var out: [String: String] = [:]
    var i = args.startIndex
    while i < args.endIndex {
        let a = args[i]
        if a.hasPrefix("--") {
            let name = String(a.dropFirst(2))
            if let eq = name.firstIndex(of: "=") {
                out[String(name[..<eq])] = String(name[name.index(after: eq)...])
            } else if i + 1 < args.endIndex, !args[i + 1].hasPrefix("--") {
                out[name] = args[i + 1]
                i += 1
            } else {
                out[name] = "true"
            }
        }
        i += 1
    }
    return out
}

/// AppleScript string literal.
func asLiteral(_ s: String) -> String {
    let flat = s.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
    return "\"" + flat.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
}

/// App not running: spawn osascript detached and do not wait for it.
func fallbackNotify(_ e: PetEvent) {
    let script = "display notification \(asLiteral(e.body)) with title \(asLiteral("Kairo: " + e.title))"
    if let log = KairoEnv.value("FALLBACK_LOG") {
        if !FileManager.default.fileExists(atPath: log) { FileManager.default.createFile(atPath: log, contents: nil) }
        if let h = FileHandle(forWritingAtPath: log) {
            h.seekToEndOfFile()
            h.write(Data((script + "\n").utf8))
            try? h.close()
        }
        return
    }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-e", script]
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try? p.run()
}

func printJSON<T: Encodable>(_ v: T) {
    if let d = try? PetJSON.encoder(pretty: true).encode(v) { print(String(decoding: d, as: UTF8.self)) }
}

struct UsageOut: Encodable { var running: Bool; var readings: [UsageReading] }
struct NotRunning: Encodable { var running = false }

let paths = PetPaths.default()
/// v0.1.2: Kairo's socket. While upgrading, an old AgentPet may still be the one running: if Kairo's socket
/// does not exist at all (an instant failure, so the 1 s budget holds), use AgentPet's `pet.sock` once.
/// Never with a `KAIRO_HOME` override (dev and test runs).
let sock: String = {
    let kairo = paths.socketURL.path
    guard KairoEnv.value("HOME") == nil, !FileManager.default.fileExists(atPath: kairo) else { return kairo }
    let legacy = PetPaths.legacy.legacySocketURL.path
    return FileManager.default.fileExists(atPath: legacy) ? legacy : kairo
}()
let argv = CommandLine.arguments.dropFirst()
let command = argv.first ?? "--help"
let flags = parseFlags(argv.dropFirst())

switch command {
case "notify":
    let title = flags["title"] ?? ""
    guard !title.isEmpty, title != "true" else {
        stderr("kairo notify: --title is required")
        exit(0)
    }
    var event = PetEvent(
        id: flags["id"] ?? UUID().uuidString,
        type: flags["type"] ?? "notify",
        source: {
            let src = (flags["source"] ?? "cli").lowercased()
            if PetEvent.knownSources.contains(src) { return src }
            stderr("kairo notify: unknown --source \(src); use \(PetEvent.knownSources.sorted().joined(separator: "|")). Sending as cli")
            return "cli"
        }(),
        title: title,
        body: flags["body"].flatMap { $0 == "true" ? nil : $0 } ?? "",
        dedupeKey: flags["dedupe-key"],
        ttlSeconds: flags["ttl"].flatMap(Int.init))
    if let a = flags["anim"] {
        if let v = PetEvent.Anim(rawValue: a) { event.anim = v } else { stderr("kairo notify: unknown --anim \(a), using alert") }
    }
    if let p = flags["priority"] {
        if let v = PetEvent.Priority(rawValue: p) { event.priority = v } else { stderr("kairo notify: unknown --priority \(p), using normal") }
    }
    switch event.normalized() {
    case .failure(let err):
        stderr("kairo notify: \(err)")
    case .success(let e):
        do {
            let ack = try PetClient.send(WireRequest(op: .event, event: e), socketPath: sock)
            if !ack.ok { stderr("kairo notify: \(ack.error ?? "rejected")") }
        } catch {
            fallbackNotify(e)
        }
    }

case "status":
    let ack = try? PetClient.send(WireRequest(op: .status), socketPath: sock)
    if flags["json"] != nil {
        if let s = ack?.status { printJSON(s) } else { printJSON(NotRunning()) }
    } else if let s = ack?.status {
        let last = s.lastRefresh.map { ISO8601.string($0) } ?? "never"
        print("Kairo: running (pid \(s.pid), up \(s.uptimeSeconds)s, \(s.accounts) accounts, threshold \(Int(s.threshold))%, last refresh \(last))")
        if let sp = s.sprites { print("  \(sp.line)") }
    } else {
        print("Kairo: not running")
    }

case "usage":
    let result: UsageOut
    if let ack = try? PetClient.send(WireRequest(op: .usage), socketPath: sock), ack.ok {
        result = UsageOut(running: true, readings: ack.readings ?? [])
    } else {
        // App down: saved readings, all stale. Never runs codexbar itself.
        let (cfg, _) = PetConfig.load(paths: paths, createIfMissing: false)
        result = UsageOut(running: false, readings: UsageEngine.readingsFromState(StateStore(url: paths.stateURL).load(), config: cfg))
    }
    if flags["json"] != nil {
        printJSON(result)
    } else {
        for r in result.readings {
            let value = r.usedPercent.map { "\(Int($0))%" } ?? (r.detail ?? "-")
            print("\(r.label.padding(toLength: 22, withPad: " ", startingAt: 0)) \(r.windowKind.padding(toLength: 7, withPad: " ", startingAt: 0)) \(value)  [\(r.freshness.rawValue)]\(r.errorMessage.map { "  \($0)" } ?? "")")
        }
        if !result.running { print("(Kairo not running: saved readings)") }
    }

case "cost":
    // App down: saved cost.json. Never runs codexbar itself.
    struct CostOut: Encodable { var running: Bool; var lastRefresh: Date?; var series: [CostSeries] }
    let out: CostOut
    if let ack = try? PetClient.send(WireRequest(op: .cost), socketPath: sock), ack.ok {
        out = CostOut(running: true, lastRefresh: ack.costRefreshedAt, series: ack.cost ?? [])
    } else {
        let saved = (try? Data(contentsOf: paths.costURL)).flatMap { try? PetJSON.decoder().decode(CostState.self, from: $0) }
        out = CostOut(running: false, lastRefresh: saved?.lastRefresh, series: saved?.series ?? [])
    }
    if flags["json"] != nil {
        printJSON(out)
    } else {
        for s in out.series {
            let total: String
            switch s.state {
            case .noHistory: total = "no history"
            case .error: total = "error: \(s.errorMessage ?? "?")"
            case .ok: total = s.totalCostUSD.map { String(format: "$%.2f", $0) } ?? "unpriced"
            }
            print("\(s.label.padding(toLength: 26, withPad: " ", startingAt: 0)) \(s.attribution.rawValue.padding(toLength: 12, withPad: " ", startingAt: 0)) \(s.days.count)d  \(s.totalTokens) tokens  \(total)")
        }
        if !out.running { print("(Kairo not running: saved cost history)") }
    }

case "pomodoro":
    let rest = Array(argv.dropFirst())
    let sub = rest.first ?? "status"
    var nums: [Int] = []
    var named: [String: Int] = [:]
    for a in rest.dropFirst() where !a.hasPrefix("--") {
        if let eq = a.firstIndex(of: "="), let n = Int(a[a.index(after: eq)...]) { named[String(a[..<eq])] = n }
        else if let n = Int(a) { nums.append(n) }
        else { stderr("kairo pomodoro: ignoring \(a)") }
    }
    let action: PomodoroCommand.Action
    switch sub {
    case "start": action = .start
    case "stop": action = .stop
    case "status": action = .status
    default:
        stderr("kairo pomodoro: use start [WORK] [BREAK] | stop | status")
        exit(0)
    }
    let cmd = PomodoroCommand(action: action, workMinutes: named["work"] ?? nums.first,
                              breakMinutes: named["break"] ?? (nums.count > 1 ? nums[1] : nil))
    let ack = try? PetClient.send(WireRequest(op: .pomodoro, pomodoro: cmd), socketPath: sock)
    var st = ack?.pomodoro
    if ack == nil {
        // App down: start/stop need the app (it owns the timer); status reads the saved timer.
        if action != .status { print("Kairo: not running, pomodoro not changed. Start Kairo first.") }
        let saved = (try? Data(contentsOf: paths.pomodoroURL)).flatMap { try? PetJSON.decoder().decode(PomodoroState.self, from: $0) }
        st = Pomodoro.status(saved, now: Date())
    } else if let a = ack, !a.ok {
        stderr("kairo pomodoro: \(a.error ?? "rejected")")
    }
    if flags["json"] != nil {
        if let st { printJSON(st) }
    } else if let st {
        if st.running, let phase = st.phase, let left = st.remainingSeconds {
            print("Pomodoro: \(phase), \(left / 60)m \(left % 60)s left (work \(st.workMinutes ?? 0) / break \(st.breakMinutes ?? 0), \(st.completedWork ?? 0) done)")
        } else {
            print("Pomodoro: stopped")
        }
    }

case "calendar":
    if let ack = try? PetClient.send(WireRequest(op: .calendar), socketPath: sock), let c = ack.calendar {
        if flags["json"] != nil {
            printJSON(c)
        } else {
            print("Calendar: \(c.enabled ? "on" : "off"), access \(c.authorization.rawValue), reminders \(c.reminderMinutes.map(String.init).joined(separator: ", ")) min")
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            for e in c.upcoming { print("  \(f.string(from: e.start))  \(e.title)") }
            if let n = c.upcomingCount, c.upcoming.isEmpty {
                // v0.2.3: event details stay inside the app; the panel's Calendar tab shows them.
                print("  \(n) upcoming \(n == 1 ? "event" : "events") (open the panel's Calendar tab to see them)")
            }
            if c.authorization == .noUsageString { print("  (run Kairo.app, from scripts/install-app, to use the calendar)") }
        }
    } else {
        print("Kairo: not running")
    }

case "panel":
    // v1.8: the tabbed panel's model, exactly what the app renders. Needs the app (it owns the live data).
    if let ack = try? PetClient.send(WireRequest(op: .panel), socketPath: sock), ack.ok, let panel = ack.panel {
        if flags["json"] != nil {
            printJSON(panel)
        } else {
            for p in panel.providers {
                for a in p.accounts {
                    let state = a.notSetUp ? "not set up" : (a.updated ?? "no reading")
                    print("\(a.displayName)\(a.plan.map { " (\($0))" } ?? ""): \(state)")
                    for w in a.windows where !w.isBilling {
                        print("  \(w.title): \(w.leftPercent.map { "\(Int($0))% left" } ?? "-")  \(w.resetText ?? "")  \(w.pace?.text ?? "")")
                    }
                }
            }
        }
    } else {
        if flags["json"] != nil { printJSON(NotRunning()) } else { print("Kairo: not running") }
    }

case "stats":
    // v1.8: memory, CPU, codexbar runs, last scan times, live child process groups.
    if let ack = try? PetClient.send(WireRequest(op: .stats), socketPath: sock), ack.ok, let st = ack.stats {
        if flags["json"] != nil {
            printJSON(st)
        } else {
            func secs(_ v: Double?) -> String { v.map { String(format: "%.2f s", $0) } ?? "-" }
            print("Kairo: up \(st.uptimeSeconds)s")
            print("  memory: \(String(format: "%.1f", Double(st.memoryBytes) / 1_048_576)) MB (\(st.memoryMeasure))")
            print("  cpu: \(String(format: "%.2f", st.cpuSeconds)) s since launch")
            print("  codexbar runs: \(st.codexbarRuns), live child groups: \(st.liveChildGroups)")
            print("  last usage scan: \(secs(st.lastUsageScanSeconds)), last cost scan: \(secs(st.lastCostScanSeconds))")
        }
    } else {
        if flags["json"] != nil { printJSON(NotRunning()) } else { print("Kairo: not running") }
    }

case "--help", "-h", "help":
    print(help)

default:
    stderr("pet: unknown command \(command)")
    stderr(help)
}
exit(0)
