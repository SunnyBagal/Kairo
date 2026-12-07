import Foundation

/// CONTRACTS.md section 4. One JSON object per line, one ack line back.
public let petProtocolVersion = 1
public let maxLineBytes = 64 * 1024
/// v1.4: replies (cost history) may be larger than requests. Requests stay at 64 KiB.
public let maxAckBytes = 1024 * 1024

public struct WireRequest: Codable, Sendable {
    public enum Op: String, Codable, Sendable { case event, status, usage, ping, cost, pomodoro, calendar }
    public var v: Int
    public var op: Op
    public var event: PetEvent?
    /// v1.6, op `pomodoro`.
    public var pomodoro: PomodoroCommand?

    public init(op: Op, event: PetEvent? = nil, pomodoro: PomodoroCommand? = nil) {
        self.v = petProtocolVersion
        self.op = op
        self.event = event
        self.pomodoro = pomodoro
    }
}

public struct PetStatus: Codable, Sendable, Equatable {
    public var version: String
    public var pid: Int32
    public var uptimeSeconds: Int
    public var lastRefresh: Date?
    public var accounts: Int
    public var threshold: Double

    public init(version: String, pid: Int32, uptimeSeconds: Int, lastRefresh: Date?, accounts: Int, threshold: Double) {
        self.version = version
        self.pid = pid
        self.uptimeSeconds = uptimeSeconds
        self.lastRefresh = lastRefresh
        self.accounts = accounts
        self.threshold = threshold
    }
}

public struct WireAck: Codable, Sendable {
    public var v: Int
    public var ok: Bool
    public var op: WireRequest.Op?
    public var id: String?
    public var duplicate: Bool?
    public var status: PetStatus?
    public var readings: [UsageReading]?
    public var error: String?
    /// v1.4, op `cost`.
    public var cost: [CostSeries]?
    public var costRefreshedAt: Date?
    /// v1.6, ops `pomodoro` and `calendar`.
    public var pomodoro: PomodoroStatus?
    public var calendar: CalendarStatus?

    public init(ok: Bool, op: WireRequest.Op? = nil, id: String? = nil, duplicate: Bool? = nil,
                status: PetStatus? = nil, readings: [UsageReading]? = nil, error: String? = nil,
                cost: [CostSeries]? = nil, costRefreshedAt: Date? = nil,
                pomodoro: PomodoroStatus? = nil, calendar: CalendarStatus? = nil) {
        self.pomodoro = pomodoro
        self.calendar = calendar
        self.cost = cost
        self.costRefreshedAt = costRefreshedAt
        self.v = petProtocolVersion
        self.ok = ok
        self.op = op
        self.id = id
        self.duplicate = duplicate
        self.status = status
        self.readings = readings
        self.error = error
    }

    public static func failure(_ message: String) -> WireAck { WireAck(ok: false, error: message) }
}

public let agentPetVersion = "0.1.0"

public enum PetJSON {
    public static func encoder(pretty: Bool = false) -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .custom { date, enc in
            var c = enc.singleValueContainer()
            try c.encode(ISO8601.string(date))
        }
        e.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { dec in
            let s = try dec.singleValueContainer().decode(String.self)
            if let date = ISO8601.parse(s) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: dec.codingPath, debugDescription: "bad date"))
        }
        return d
    }

    /// One value as a single line ending in "\n".
    public static func line<T: Encodable>(_ value: T) throws -> Data {
        var data = try encoder().encode(value)
        data.append(0x0A)
        return data
    }
}

public enum ISO8601 {
    public static func parse(_ s: String) -> Date? {
        let f1 = ISO8601DateFormatter()
        f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f1.date(from: s) { return d }
        let f2 = ISO8601DateFormatter()
        f2.formatOptions = [.withInternetDateTime]
        return f2.date(from: s)
    }

    public static func string(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }

    /// Floored to the minute, UTC: "2026-12-07T15:50Z".
    public static func minute(_ d: Date) -> String {
        let floored = Date(timeIntervalSince1970: (d.timeIntervalSince1970 / 60).rounded(.down) * 60)
        return minuteFormatter().string(from: floored)
    }

    public static func parseMinute(_ s: String) -> Date? { minuteFormatter().date(from: s) }

    static func minuteFormatter() -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm'Z'"
        return f
    }
}
