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
                once.resume(RunResult(exitCode: proc.terminationStatus, stdout: collector.out, stderr: collector.err, timedOut: false))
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
                if p.isRunning {
                    p.terminate()
                    let pid = p.processIdentifier
                    DispatchQueue.global().asyncAfter(deadline: .now() + 1) { if p.isRunning { kill(pid, SIGKILL) } }
                }
                once.resume(RunResult(exitCode: -1, stdout: Data(), stderr: Data(), timedOut: true))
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

/// Read-only launch (CONTRACTS.md section 3): CodexBar runs under sandbox-exec with writes denied to every
/// agent and CodexBar config directory and the Keychain folder, and with CodexBar's own Keychain access
/// disabled. Fail-closed: without sandbox-exec, CodexBar is not run.
public enum ReadOnlyLaunch {
    public static let sandboxExec = "/usr/bin/sandbox-exec"

    public static func deniedPaths(home: String) -> [String] {
        // The sandbox matches real paths: resolve symlinks (e.g. /tmp -> /private/tmp).
        // Foundation's resolvingSymlinksInPath strips /private, so use realpath(3).
        let realHome = realpath(home, nil).map { p in defer { free(p) }; return String(cString: p) } ?? home
        return [".config/codexbar", ".codexbar", ".claude", ".codex", ".gemini", ".cursor", ".grok", "Library/Keychains"]
            .map { "\(realHome)/\($0)" }
    }

    public static func profile(home: String) -> String {
        let paths = deniedPaths(home: home).map { "(subpath \"\($0.replacingOccurrences(of: "\"", with: ""))\")" }.joined(separator: " ")
        return "(version 1)(allow default)(deny file-write* \(paths))"
    }

    public static func environment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        env["CODEXBAR_DISABLE_KEYCHAIN_ACCESS"] = "1"
        return env
    }

    /// (executable, arguments) that run `bin args` inside the sandbox, or nil if the sandbox is unavailable.
    public static func wrap(bin: String, arguments: [String], home: String = NSHomeDirectory()) -> (String, [String])? {
        guard FileManager.default.isExecutableFile(atPath: sandboxExec) else { return nil }
        return (sandboxExec, ["-p", profile(home: home), bin] + arguments)
    }
}

public enum CodexBarLocator {
    /// CONTRACTS.md section 3: CODEXBAR_PATH, then the usual Homebrew paths, then PATH.
    public static func path(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        if let p = environment["CODEXBAR_PATH"], !p.isEmpty { return p }
        var candidates = ["/opt/homebrew/bin/codexbar", "/usr/local/bin/codexbar"]
        for dir in (environment["PATH"] ?? "").split(separator: ":") { candidates.append("\(dir)/codexbar") }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

/// Fetches every enabled provider in parallel. Each invocation has its own timeout and its own error,
/// so one slow or expired source never delays or hides another. `onResult` fires as each one finishes.
public struct UsageFetcher: Sendable {
    public var runner: CommandRunner
    public var codexbarPath: String?

    public init(runner: CommandRunner = ProcessRunner(), codexbarPath: String? = CodexBarLocator.path()) {
        self.runner = runner
        self.codexbarPath = codexbarPath
    }

    public func fetchAll(_ config: PetConfig,
                         now: @escaping @Sendable () -> Date = Date.init,
                         onResult: (@Sendable (FetchResult) async -> Void)? = nil) async -> [FetchResult] {
        let specs = config.enabledProviders
        guard let bin = codexbarPath else {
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
        return await withTaskGroup(of: (Int, FetchResult).self) { group in
            for (i, job) in jobs.enumerated() {
                group.addTask {
                    let r = await Self.fetchOne(runner: runner, bin: bin, provider: job.0, allAccounts: job.1, timeout: timeout, now: now)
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
                         timeout: TimeInterval, now: @Sendable () -> Date) async -> FetchResult {
        let start = Date()
        guard FileManager.default.isExecutableFile(atPath: bin) else {
            return FetchResult(provider: provider, allAccounts: allAccounts, accounts: [],
                               errors: ["codexbar not found at \(bin)"], fetchedAt: now(), durationMs: 0, succeeded: false)
        }
        guard let (exe, args) = ReadOnlyLaunch.wrap(bin: bin, arguments: arguments(provider: provider, allAccounts: allAccounts)) else {
            return FetchResult(provider: provider, allAccounts: allAccounts, accounts: [],
                               errors: ["read-only sandbox unavailable; codexbar not run"], fetchedAt: now(), durationMs: 0)
        }
        let r = await runner.run(executable: exe, arguments: args, environment: ReadOnlyLaunch.environment(), timeout: timeout)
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
