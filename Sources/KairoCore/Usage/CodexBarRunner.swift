import Foundation

public struct RunResult: Sendable {
    public var exitCode: Int32
    public var stdout: Data
    public var stderr: Data
    public var timedOut: Bool
    public var launchError: String?
}

public protocol CommandRunner: Sendable {
    func run(executable: String, arguments: [String], environment: [String: String]?, timeout: TimeInterval) async -> RunResult
}

extension CommandRunner {
    public func run(executable: String, arguments: [String], timeout: TimeInterval) async -> RunResult {
        await run(executable: executable, arguments: arguments, environment: nil, timeout: timeout)
    }
}

/// Runs a process with one hard deadline measured from before launch. At the deadline the call returns
/// (timedOut) even if the parent already exited and a descendant still holds the pipes; the parent is
/// terminated, then killed.
public struct ProcessRunner: CommandRunner {
    public init() {}

    public func run(executable: String, arguments: [String], environment: [String: String]?, timeout: TimeInterval) async -> RunResult {
        await withCheckedContinuation { (cont: CheckedContinuation<RunResult, Never>) in
            let once = Once(cont)
            let deadline = DispatchTime.now() + timeout
            let p = Process()
            p.executableURL = URL(fileURLWithPath: executable)
            p.arguments = arguments
            if let environment { p.environment = environment }
            p.standardInput = FileHandle.nullDevice
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            let collector = PipeCollector()
            collector.prepare()  // enter the group before launch so a fast exit still waits for output

            p.terminationHandler = { proc in
                // Pipes close when the process (and children holding them) exit.
                collector.waitForBoth(until: deadline)
                if DispatchTime.now() >= deadline {
                    once.resume(RunResult(exitCode: -1, stdout: Data(), stderr: Data(), timedOut: true))
                } else {
                    once.resume(RunResult(exitCode: proc.terminationStatus, stdout: collector.out, stderr: collector.err, timedOut: false))
                }
            }
            do {
                try p.run()
            } catch {
                collector.abandon()
                once.resume(RunResult(exitCode: -1, stdout: Data(), stderr: Data(), timedOut: false,
                                      launchError: "cannot run \(executable): \(error.localizedDescription)"))
                return
            }
            collector.start(out: out.fileHandleForReading, err: err.fileHandleForReading)

            DispatchQueue.global().asyncAfter(deadline: deadline) {
                // Claim the timeout outcome first, then signal, so the termination handler cannot win the race.
                once.resume(RunResult(exitCode: -1, stdout: Data(), stderr: Data(), timedOut: true))
                if p.isRunning {
                    p.terminate()
                    let pid = p.processIdentifier
                    DispatchQueue.global().asyncAfter(deadline: .now() + 1) { if p.isRunning { kill(pid, SIGKILL) } }
                }
            }
        }
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<RunResult, Never>?
    init(_ c: CheckedContinuation<RunResult, Never>) { cont = c }
    func resume(_ r: RunResult) {
        lock.lock(); let c = cont; cont = nil; lock.unlock()
        c?.resume(returning: r)
    }
}

private final class PipeCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var _out = Data(), _err = Data()
    private let group = DispatchGroup()

    var out: Data { lock.lock(); defer { lock.unlock() }; return _out }
    var err: Data { lock.lock(); defer { lock.unlock() }; return _err }

    func prepare() { group.enter(); group.enter() }
    func abandon() { group.leave(); group.leave() }

    func start(out: FileHandle, err: FileHandle) {
        read(out) { d in self.lock.lock(); self._out = d; self.lock.unlock() }
        read(err) { d in self.lock.lock(); self._err = d; self.lock.unlock() }
    }

    private func read(_ h: FileHandle, _ store: @escaping @Sendable (Data) -> Void) {
        DispatchQueue.global().async {
            store(h.readDataToEndOfFile())
            self.group.leave()
        }
    }

    func waitForBoth(until deadline: DispatchTime) { _ = group.wait(timeout: deadline) }
}

/// Read-only launch (CONTRACTS.md section 3). CodexBar runs under sandbox-exec with ALL file writes denied
/// except temp folders and /dev; agent, CodexBar and Keychain folders (including ones moved by env overrides
/// such as CODEX_HOME or CODEXBAR_CONFIG) are denied again after that, so they stay read-only even if they live
/// under a temp folder. CodexBar's own Keychain access is disabled. Fail-closed: no sandbox-exec, no run.
public enum ReadOnlyLaunch {
    public static let sandboxExec = "/usr/bin/sandbox-exec"

    static func real(_ path: String) -> String {
        // Foundation's resolvingSymlinksInPath strips /private, so use realpath(3); fall back for missing paths.
        if let p = realpath(path, nil) { defer { free(p) }; return String(cString: p) }
        let parent = (path as NSString).deletingLastPathComponent
        guard parent != path, !parent.isEmpty else { return path }
        return (real(parent) as NSString).appendingPathComponent((path as NSString).lastPathComponent)
    }

    public static func deniedPaths(home: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        let h = real(home)
        var paths = [".config/codexbar", ".codexbar", ".claude", ".codex", ".gemini", ".cursor", ".grok",
                     "Library/Keychains", "Library/Application Support/CodexBar"].map { "\(h)/\($0)" }
        for key in ["CODEX_HOME", "CLAUDE_CONFIG_DIR", "GEMINI_HOME", "XDG_CONFIG_HOME"] {
            if let v = environment[key], v.hasPrefix("/") { paths.append(real(v)) }
        }
        if let c = environment["CODEXBAR_CONFIG"], c.hasPrefix("/") { paths.append(real((c as NSString).deletingLastPathComponent)) }
        // Extra Claude config dirs (~/.claude-b, ~/.claude-work, ...) used through CLAUDE_CONFIG_DIR.
        for name in (try? FileManager.default.contentsOfDirectory(atPath: h)) ?? [] where name.hasPrefix(".claude") {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: "\(h)/\(name)", isDirectory: &isDir), isDir.boolValue { paths.append("\(h)/\(name)") }
        }
        return Array(Set(paths)).sorted()
    }

    /// `codexbar cost` keeps its log-scan and price caches here and fails ("The file couldn't be saved") if it
    /// cannot write them. Cost runs only (CONTRACTS v1.4 section 3b); usage runs never get these.
    public static func costCachePaths(home: String) -> [String] {
        let h = real(home)
        return ["\(h)/Library/Caches/CodexBar/cost-usage", "\(h)/Library/Caches/CodexBar/model-pricing"]
    }

    public static func allowedWritePaths(environment: [String: String] = ProcessInfo.processInfo.environment,
                                         extra: [String] = []) -> [String] {
        var paths = ["/private/var/folders", "/private/tmp", "/dev"] + extra
        if let t = environment["TMPDIR"], t.hasPrefix("/") { paths.append(real(t)) }
        return Array(Set(paths)).sorted()
    }

    public static func profile(home: String, environment: [String: String] = ProcessInfo.processInfo.environment,
                               extraWritable: [String] = []) -> String {
        func sub(_ ps: [String]) -> String { ps.map { "(subpath \"\($0.replacingOccurrences(of: "\"", with: ""))\")" }.joined(separator: " ") }
        return "(version 1)(allow default)(deny file-write*)"
            + "(allow file-write* \(sub(allowedWritePaths(environment: environment, extra: extraWritable))))"
            + "(deny file-write* \(sub(deniedPaths(home: home, environment: environment))))"
    }

    public static func environment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        env["CODEXBAR_DISABLE_KEYCHAIN_ACCESS"] = "1"
        return env
    }

    /// (executable, arguments) that run `bin args` inside the sandbox, or nil if the sandbox is unavailable.
    public static func wrap(bin: String, arguments: [String], home: String = NSHomeDirectory(),
                            environment: [String: String] = ProcessInfo.processInfo.environment,
                            extraWritable: [String] = []) -> (String, [String])? {
        guard FileManager.default.isExecutableFile(atPath: sandboxExec) else { return nil }
        return (sandboxExec, ["-p", profile(home: home, environment: environment, extraWritable: extraWritable), bin] + arguments)
    }
}

public enum CodexBarLocator {
    public static let homebrewPaths = ["/opt/homebrew/bin/codexbar", "/usr/local/bin/codexbar"]

    /// CONTRACTS.md section 3 (v1.7): CODEXBAR_PATH (dev and tests), then `codexbarPath` in config.json, then PATH,
    /// then the Homebrew locations. An app opened from Finder or Spotlight gets a minimal PATH, hence the last step.
    public static func path(config: PetConfig? = nil,
                            environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        if let p = environment["CODEXBAR_PATH"], !p.isEmpty { return p }
        var candidates: [String] = []
        if let p = config?.codexbarPath, !p.isEmpty { candidates.append((p as NSString).expandingTildeInPath) }
        for dir in (environment["PATH"] ?? "").split(separator: ":") where dir.hasPrefix("/") { candidates.append("\(dir)/codexbar") }
        candidates += homebrewPaths
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

/// Fetches every enabled provider in parallel. Each invocation has its own timeout and its own error,
/// so one slow or expired source never delays or hides another. `onResult` fires as each one finishes.
public struct UsageFetcher: Sendable {
    public var runner: CommandRunner
    public var codexbarPath: String?
    /// Base environment for codexbar (the sandbox adds the keychain switch). Default: this process's. Tests pass
    /// their own so nothing is shared through setenv.
    public var environment: [String: String]

    /// `codexbarPath` nil = look it up for each run with `CodexBarLocator.path(config:environment:)`.
    public init(runner: CommandRunner = ProcessRunner(), codexbarPath: String? = nil,
                environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.runner = runner
        self.codexbarPath = codexbarPath
        self.environment = environment
    }

    public func fetchAll(_ config: PetConfig,
                         now: @escaping @Sendable () -> Date = Date.init,
                         onResult: (@Sendable (FetchResult) async -> Void)? = nil) async -> [FetchResult] {
        let specs = config.enabledProviders
        guard let bin = codexbarPath ?? CodexBarLocator.path(config: config, environment: environment) else {
            return specs.map {
                FetchResult(provider: $0.id, accounts: [], errors: ["codexbar not found (set CODEXBAR_PATH)"], fetchedAt: now())
            }
        }
        var jobs: [(String, Bool)] = []
        for spec in specs {
            jobs.append((spec.id, false))
            if spec.allAccounts { jobs.append((spec.id, true)) }
        }
        let timeout = config.fetchTimeoutSeconds
        let runner = self.runner
        let env = self.environment
        return await withTaskGroup(of: (Int, FetchResult).self) { group in
            for (i, job) in jobs.enumerated() {
                group.addTask {
                    let r = await Self.fetchOne(runner: runner, bin: bin, provider: job.0, allAccounts: job.1, timeout: timeout,
                                                environment: env, now: now)
                    await onResult?(r)
                    return (i, r)
                }
            }
            var results: [(Int, FetchResult)] = []
            for await r in group { results.append(r) }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    public static func arguments(provider: String, allAccounts: Bool) -> [String] {
        var args = ["--format", "json", "--provider", provider]
        if allAccounts { args.append("--all-accounts") }
        return args
    }

    static func fetchOne(runner: CommandRunner, bin: String, provider: String, allAccounts: Bool,
                         timeout: TimeInterval, environment: [String: String] = ProcessInfo.processInfo.environment,
                         now: @Sendable () -> Date) async -> FetchResult {
        let start = Date()
        guard FileManager.default.isExecutableFile(atPath: bin) else {
            return FetchResult(provider: provider, allAccounts: allAccounts, accounts: [],
                               errors: ["codexbar not found at \(bin)"], fetchedAt: now(), durationMs: 0, succeeded: false)
        }
        guard let (exe, args) = ReadOnlyLaunch.wrap(bin: bin, arguments: arguments(provider: provider, allAccounts: allAccounts),
                                                    environment: environment) else {
            return FetchResult(provider: provider, allAccounts: allAccounts, accounts: [],
                               errors: ["read-only sandbox unavailable; codexbar not run"], fetchedAt: now(), durationMs: 0)
        }
        let r = await runner.run(executable: exe, arguments: args, environment: ReadOnlyLaunch.environment(base: environment), timeout: timeout)
        let fetchedAt = now()
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        func result(_ accounts: [RawAccount], _ errors: [String], ok: Bool) -> FetchResult {
            FetchResult(provider: provider, allAccounts: allAccounts, accounts: accounts, errors: errors,
                        fetchedAt: fetchedAt, durationMs: ms, succeeded: ok)
        }
        if let launch = r.launchError { return result([], [Redact.message(launch)], ok: false) }
        if r.timedOut { return result([], ["timed out after \(Int(timeout))s"], ok: false) }
        var (accounts, errors) = CodexBarParser.parse(r.stdout, provider: provider, allAccountsRun: allAccounts)
        if allAccounts && accounts.isEmpty && errors == ["no output from codexbar"] { errors = [] }
        if r.exitCode != 0 {
            // A failed invocation never alerts: its rows are shown as stale with this error.
            if errors.isEmpty && (!accounts.isEmpty || !allAccounts) { errors.append("codexbar exited \(r.exitCode)") }
            return result(accounts, errors, ok: accounts.isEmpty && errors.isEmpty)
        }
        return result(accounts, errors, ok: true)
    }
}
