import Foundation

public enum MemoryChangeBasis: Equatable, Sendable {
    case comparable, membershipChanged, unverified
}

public struct MemoryChange: Sendable {
    public let bytes: Int64
    public let observedFor: TimeInterval
    public let basis: MemoryChangeBasis

    public init(bytes: Int64, observedFor: TimeInterval, basis: MemoryChangeBasis = .comparable) {
        self.bytes = bytes
        self.observedFor = observedFor
        self.basis = basis
    }
}

public struct SwapActivity: Sendable {
    public let inBytes: UInt64
    public let outBytes: UInt64
    public let observedFor: TimeInterval

    public init(inBytes: UInt64, outBytes: UInt64, observedFor: TimeInterval) {
        self.inBytes = inBytes
        self.outBytes = outBytes
        self.observedFor = observedFor
    }
}

public struct ResourceTrends: Sendable {
    public let groups: [String: MemoryChange]
    public let swap: SwapActivity?
}

public struct ResourceTrendTracker: Sendable {
    private let window: TimeInterval = 60
    private let minimumDuration: TimeInterval = 15
    private let maximumPoints = 24

    private struct Point<Value: Sendable>: Sendable {
        let uptime: TimeInterval
        let value: Value
    }

    private struct GroupHistory: Sendable {
        let startedAt: Date?
        var points: [Point<UInt64>] = []
        var previousMembers: Set<ProcessIdentity>?
        var membershipChangedAt: TimeInterval?
        var unverifiedAt: TimeInterval?
    }

    private var groups: [String: GroupHistory] = [:]
    private var swap: [Point<SystemMemoryDetails>] = []
    private var lastUptime: TimeInterval?

    public init() {}

    public mutating func reset() {
        groups.removeAll(keepingCapacity: true)
        swap.removeAll(keepingCapacity: true)
        lastUptime = nil
    }

    public mutating func observe(
        _ observations: [GroupObservation], memory: SystemMemoryDetails?, uptime: TimeInterval,
        suspended: Bool = false
    ) -> ResourceTrends {
        if suspended || lastUptime.map({ !(0...RecommendationEngine.maximumSampleGap).contains(uptime - $0) }) == true {
            reset()
        }
        lastUptime = uptime

        var current = [String: GroupHistory](minimumCapacity: observations.count)
        var changes: [String: MemoryChange] = [:]
        for group in observations where group.kind != .system && group.inaccessibleCount == 0 {
            guard let footprint = group.footprint else { continue }
            var history = groups.removeValue(forKey: group.id) ?? GroupHistory(startedAt: group.startedAt)
            if history.startedAt != group.startedAt {
                history = GroupHistory(startedAt: group.startedAt)
            }

            if let members = group.memberIdentities, !members.isEmpty {
                if let previous = history.previousMembers, previous != members {
                    history.membershipChangedAt = uptime
                }
                history.previousMembers = members
            } else {
                history.previousMembers = nil
                history.unverifiedAt = uptime
            }
            Self.record(Point(uptime: uptime, value: footprint), in: &history.points, window: window, limit: maximumPoints)
            if let first = history.points.first, uptime - first.uptime >= minimumDuration {
                let basis: MemoryChangeBasis
                if let changedAt = history.membershipChangedAt, changedAt > first.uptime {
                    basis = .membershipChanged
                } else if let unverifiedAt = history.unverifiedAt, unverifiedAt >= first.uptime {
                    basis = .unverified
                } else {
                    basis = .comparable
                }
                changes[group.id] = MemoryChange(
                    bytes: Int64(clamping: footprint) - Int64(clamping: first.value),
                    observedFor: uptime - first.uptime, basis: basis
                )
            }
            current[group.id] = history
        }
        groups = current

        var swapActivity: SwapActivity?
        if let memory {
            if let last = swap.last?.value, last.swapInBytes > memory.swapInBytes || last.swapOutBytes > memory.swapOutBytes {
                swap.removeAll(keepingCapacity: true)
            }
            Self.record(Point(uptime: uptime, value: memory), in: &swap, window: window, limit: maximumPoints)
            if let first = swap.first, uptime - first.uptime >= minimumDuration {
                swapActivity = SwapActivity(
                    inBytes: memory.swapInBytes - first.value.swapInBytes,
                    outBytes: memory.swapOutBytes - first.value.swapOutBytes,
                    observedFor: uptime - first.uptime
                )
            }
        } else {
            swap.removeAll(keepingCapacity: true)
        }

        return ResourceTrends(groups: changes, swap: swapActivity)
    }

    private static func record<Value>(
        _ point: Point<Value>, in points: inout [Point<Value>], window: TimeInterval, limit: Int
    ) {
        points.append(point)
        let first = points.firstIndex { point.uptime - $0.uptime <= window } ?? points.count
        let excess = max(first, points.count - limit)
        if excess > 0 { points.removeFirst(excess) }
    }
}
