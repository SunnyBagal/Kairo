import Darwin
import Foundation

/// CONTRACTS v1.8 section 14.6: op `stats` / `kairo stats`. Cheap to compute; read on request only.
public struct AppStats: Codable, Sendable, Equatable {
    /// Physical footprint (`proc_pid_rusage` RUSAGE_INFO_V2 `ri_phys_footprint`, what Activity Monitor calls Memory).
    public var memoryBytes: UInt64
    public var memoryMeasure: String
    /// User + system CPU time since launch (`getrusage(RUSAGE_SELF)`).
    public var cpuSeconds: Double
    public var uptimeSeconds: Int
    /// codexbar (and other) child runs since launch.
    public var codexbarRuns: Int
    /// Wall time of the last usage refresh and the last cost scan, nil before the first.
    public var lastUsageScanSeconds: Double?
    public var lastCostScanSeconds: Double?
    /// Process groups started by the app that still have a live process (should be 0 when idle).
    public var liveChildGroups: Int

    public static func collect(startedAt: Date, lastUsageScan: Double?, lastCostScan: Double?, now: Date = Date()) -> AppStats {
        var info = rusage_info_v2()
        let rc = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V2, $0) }
        }
        let footprint: UInt64 = rc == 0 ? info.ri_phys_footprint : 0
        var ru = rusage()
        getrusage(RUSAGE_SELF, &ru)
        let cpu = Double(ru.ru_utime.tv_sec + ru.ru_stime.tv_sec) + Double(ru.ru_utime.tv_usec + ru.ru_stime.tv_usec) / 1e6
        return AppStats(memoryBytes: footprint, memoryMeasure: "phys_footprint", cpuSeconds: cpu,
                        uptimeSeconds: Int(now.timeIntervalSince(startedAt)),
                        codexbarRuns: ProcessTracker.shared.totalRuns,
                        lastUsageScanSeconds: lastUsageScan, lastCostScanSeconds: lastCostScan,
                        liveChildGroups: ProcessTracker.shared.liveGroups)
    }
}
