import Foundation

/// Remembers dedupeKeys for their TTL (CONTRACTS.md section 2).
public struct DedupeFilter: Sendable {
    private var expiries: [String: Date] = [:]

    public init() {}

    /// true if accepted, false if a live duplicate exists.
    public mutating func accept(_ e: PetEvent, now: Date) -> Bool {
        expiries = expiries.filter { $0.value > now }
        guard let key = e.dedupeKey, !key.isEmpty else { return true }
        if expiries[key] != nil { return false }
        expiries[key] = now.addingTimeInterval(TimeInterval(e.effectiveTTL))
        return true
    }
}

public enum BusMessage: Sendable {
    case event(PetEvent)
    case usage([UsageReading])
    case refreshing(Bool)
}

/// In-process fan-out on the main actor. Producers outside the app go through `pet notify`.
@MainActor
public final class EventBus {
    public typealias Subscriber = @MainActor (BusMessage) -> Void
    private var subscribers: [UUID: Subscriber] = [:]
    private var dedupe = DedupeFilter()
    private let clock: @Sendable () -> Date

    public init(clock: @escaping @Sendable () -> Date = Date.init) { self.clock = clock }

    @discardableResult
    public func subscribe(_ s: @escaping Subscriber) -> UUID {
        let id = UUID()
        subscribers[id] = s
        return id
    }

    public func unsubscribe(_ id: UUID) { subscribers[id] = nil }

    /// Publishes an event unless it is a live duplicate. Returns false for duplicates.
    @discardableResult
    public func post(_ e: PetEvent) -> Bool {
        guard dedupe.accept(e, now: clock()) else { return false }
        broadcast(.event(e))
        return true
    }

    public func broadcast(_ m: BusMessage) {
        for s in subscribers.values { s(m) }
    }
}
