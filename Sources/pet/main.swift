import Foundation
import PetCore

// `pet` never blocks its caller: 500 ms connect timeout, 1 s per exchange, exit code ALWAYS 0.
// CONTRACTS.md section 5.

let help = """
usage:
  pet notify --title TEXT [--body TEXT] [--source claude|codex|github|railway|usage|cli] [--type TYPE] [--anim ANIM]
             [--priority low|normal|high] [--dedupe-key KEY] [--ttl SECONDS] [--id UUID]
  pet status [--json]
  pet usage --json
  pet cost [--json]
  pet --help

anim: idle|alert|roar|celebrate|sleep|wake. If AgentPet is not running, notify falls back to a macOS notification.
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
    let script = "display notification \(asLiteral(e.body)) with title \(asLiteral("AgentPet: " + e.title))"
    if let log = ProcessInfo.processInfo.environment["AGENTPET_FALLBACK_LOG"], !log.isEmpty {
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
let sock = paths.socketURL.path
let argv = CommandLine.arguments.dropFirst()
let command = argv.first ?? "--help"
let flags = parseFlags(argv.dropFirst())

switch command {
case "notify":
    let title = flags["title"] ?? ""
    guard !title.isEmpty, title != "true" else {
        stderr("pet notify: --title is required")
        exit(0)
    }
    var event = PetEvent(
        id: flags["id"] ?? UUID().uuidString,
        type: flags["type"] ?? "notify",
        source: {
            let src = (flags["source"] ?? "cli").lowercased()
            if PetEvent.knownSources.contains(src) { return src }
            stderr("pet notify: unknown --source \(src); use \(PetEvent.knownSources.sorted().joined(separator: "|")). Sending as cli")
            return "cli"
        }(),
        title: title,
        body: flags["body"].flatMap { $0 == "true" ? nil : $0 } ?? "",
        dedupeKey: flags["dedupe-key"],
        ttlSeconds: flags["ttl"].flatMap(Int.init))
    if let a = flags["anim"] {
        if let v = PetEvent.Anim(rawValue: a) { event.anim = v } else { stderr("pet notify: unknown --anim \(a), using alert") }
    }
    if let p = flags["priority"] {
        if let v = PetEvent.Priority(rawValue: p) { event.priority = v } else { stderr("pet notify: unknown --priority \(p), using normal") }
    }
    switch event.normalized() {
    case .failure(let err):
        stderr("pet notify: \(err)")
    case .success(let e):
        do {
            let ack = try PetClient.send(WireRequest(op: .event, event: e), socketPath: sock)
            if !ack.ok { stderr("pet notify: \(ack.error ?? "rejected")") }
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
        print("AgentPet: running (pid \(s.pid), up \(s.uptimeSeconds)s, \(s.accounts) accounts, threshold \(Int(s.threshold))%, last refresh \(last))")
    } else {
        print("AgentPet: not running")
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
        if !result.running { print("(AgentPet not running: saved readings)") }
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
        if !out.running { print("(AgentPet not running: saved cost history)") }
    }

case "--help", "-h", "help":
    print(help)

default:
    stderr("pet: unknown command \(command)")
    stderr(help)
}
exit(0)
