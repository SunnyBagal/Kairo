import Darwin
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
/// v1.8: runs each command as the leader of its own process group (posix_spawn + POSIX_SPAWN_SETPGROUP), so a
/// timeout, or a normal exit that leaves helpers behind, can signal the whole group: SIGTERM, then SIGKILL after 1 s.
/// Only stdin (/dev/null), stdout and stderr are inherited (POSIX_SPAWN_CLOEXEC_DEFAULT). Every run is counted in
/// `ProcessTracker` for `kairo stats`.
public struct ProcessRunner: CommandRunner {
    public init() {}

    public func run(executable: String, arguments: [String], environment: [String: String]?, timeout: TimeInterval) async -> RunResult {
        await withCheckedContinuation { (cont: CheckedContinuation<RunResult, Never>) in
            let once = Once(cont)
            let deadline = DispatchTime.now() + timeout
            let out = Pipe(), err = Pipe()

            var attr: posix_spawnattr_t? = nil
            posix_spawnattr_init(&attr)
            // Own process group; only the three standard descriptors inherited; and a clean signal state: GCD worker
            // threads block most signals, and posix_spawn would copy that mask, leaving SIGTERM blocked in the child.
            posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
                                                  | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
            posix_spawnattr_setpgroup(&attr, 0)
            var noSignals = sigset_t()
            sigemptyset(&noSignals)
            posix_spawnattr_setsigmask(&attr, &noSignals)
            var allSignals = sigset_t()
            sigfillset(&allSignals)
            posix_spawnattr_setsigdefault(&attr, &allSignals)
            var actions: posix_spawn_file_actions_t? = nil
            posix_spawn_file_actions_init(&actions)
            posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
            posix_spawn_file_actions_adddup2(&actions, out.fileHandleForWriting.fileDescriptor, 1)
            posix_spawn_file_actions_adddup2(&actions, err.fileHandleForWriting.fileDescriptor, 2)
            defer {
                posix_spawnattr_destroy(&attr)
                posix_spawn_file_actions_destroy(&actions)
            }

            let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
            let envList = environment.map { $0.map { "\($0.key)=\($0.value)" } }
                ?? ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" }
            let envp: [UnsafeMutablePointer<CChar>?] = envList.map { strdup($0) } + [nil]
            defer {
                argv.forEach { free($0) }
                envp.forEach { free($0) }
            }

            var pid: pid_t = 0
            let rc = posix_spawn(&pid, executable, &actions, &attr, argv, envp)
            // The child has its copies; the parent must close the write ends or the readers never see EOF.
            try? out.fileHandleForWriting.close()
            try? err.fileHandleForWriting.close()
            guard rc == 0 else {
                once.resume(RunResult(exitCode: -1, stdout: Data(), stderr: Data(), timedOut: false,
                                      launchError: "cannot run \(executable): \(String(cString: strerror(rc)))"))
                return
            }
            let leader = pid  // immutable copy for the closures below
            ProcessTracker.shared.started(pgid: leader)

            let collector = PipeCollector()
            collector.prepare()
            collector.start(out: out.fileHandleForReading, err: err.fileHandleForReading)

            // Reaper: waits for the leader, then clears out anything left in its group.
            DispatchQueue.global(qos: .utility).async {
                var status: Int32 = 0
                while waitpid(leader, &status, 0) == -1 && errno == EINTR {}
                ProcessGroup.terminate(leader)
                collector.waitForBoth(until: deadline)
                ProcessTracker.shared.finished(pgid: leader)
                let code: Int32 = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
                if DispatchTime.now() >= deadline {
                    once.resume(RunResult(exitCode: -1, stdout: Data(), stderr: Data(), timedOut: true))
                } else {
                    once.resume(RunResult(exitCode: code, stdout: collector.out, stderr: collector.err, timedOut: false))
                }
            }

            DispatchQueue.global().asyncAfter(deadline: deadline) {
                // Claim the timeout outcome first, then signal the whole group.
                once.resume(RunResult(exitCode: -1, stdout: Data(), stderr: Data(), timedOut: true))
                ProcessGroup.terminate(leader)
            }
        }
    }
}

/// Signals a process group: SIGTERM now, SIGKILL after `grace` if anything in it is still alive.
public enum ProcessGroup {
    public static func terminate(_ pgid: pid_t, grace: TimeInterval = 1) {
        guard pgid > 1 else { return }
        guard kill(-pgid, SIGTERM) == 0 else { return }  // ESRCH: the group is already empty
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + grace) {
            if kill(-pgid, 0) == 0 { kill(-pgid, SIGKILL) }
        }
    }

    /// true while any process of the group exists.
    public static func isAlive(_ pgid: pid_t) -> Bool { pgid > 1 && kill(-pgid, 0) == 0 }
}

/// Counters for `kairo stats` (CONTRACTS v1.8 section 14.6).
public final class ProcessTracker: @unchecked Sendable {
    public static let shared = ProcessTracker()
    private let lock = NSLock()
    private var runs = 0
    private var live: Set<pid_t> = []

    public func started(pgid: pid_t) { lock.lock(); runs += 1; live.insert(pgid); lock.unlock() }
    /// The leader was reaped. The group stays tracked until no process of it is left (see `liveGroups`).
    public func finished(pgid: pid_t) {
        lock.lock(); defer { lock.unlock() }
        if !ProcessGroup.isAlive(pgid) { live.remove(pgid) }
    }

    /// codexbar (and other) runs started since launch.
    public var totalRuns: Int { lock.lock(); defer { lock.unlock() }; return runs }

    /// Process groups started by this app that still have a live process.
    public var liveGroups: Int {
        lock.lock(); defer { lock.unlock() }
        live = live.filter(ProcessGroup.isAlive)
        return live.count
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
