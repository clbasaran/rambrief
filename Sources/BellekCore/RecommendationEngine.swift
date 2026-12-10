import Foundation

public struct RecommendationEngine: Sendable {
    public static let sampleInterval: TimeInterval = 3
    public static let maximumSampleGap: TimeInterval = 5

    private let newSimulatorAge: TimeInterval = 180
    private let newWorkAge: TimeInterval = 30
    private let olderSimulatorAge: TimeInterval = 3_600
    private let requiredQuietTime: TimeInterval = 120
    private let quietCPUThreshold = 5.0

    private struct SimulatorObservation: Sendable {
        let startedAt: Date
        var quietSince: TimeInterval?
        var lastQuietAt: TimeInterval?
        var consecutiveBusySamples = 0
    }

    private var simulators: [String: SimulatorObservation] = [:]
    private var lastSample: TimeInterval?

    public init() {}

    public mutating func reset() {
        simulators.removeAll()
        lastSample = nil
    }

    public mutating func assess(
        _ groups: [GroupObservation], pressure: MemoryPressure?, date: Date, uptime: TimeInterval
    ) -> [AssessedGroup] {
        if let lastSample, !(0...Self.maximumSampleGap).contains(uptime - lastSample) {
            reset()
        }
        lastSample = uptime
        let simulatorIDs = Set(groups.lazy.filter { $0.kind == .simulator }.map(\.id))
        simulators = simulators.filter { simulatorIDs.contains($0.key) }

        return groups.map { group in
            let quietTime = observe(group, at: uptime)
            return AssessedGroup(
                group: group,
                recommendation: recommendation(for: group, pressure: pressure, date: date, quietTime: quietTime)
            )
        }
    }

    private mutating func observe(_ group: GroupObservation, at uptime: TimeInterval) -> TimeInterval {
        guard group.kind == .simulator,
              group.idleEligible, group.activeReason == nil, group.uncertainty == nil,
              let startedAt = group.startedAt, let cpu = group.cpu else {
            simulators.removeValue(forKey: group.id)
            return 0
        }

        var state = simulators[group.id] ?? SimulatorObservation(startedAt: startedAt)
        if state.startedAt != startedAt {
            state = SimulatorObservation(startedAt: startedAt)
        }
        if cpu < quietCPUThreshold {
            state.quietSince = state.quietSince ?? uptime
            state.lastQuietAt = uptime
            state.consecutiveBusySamples = 0
        } else {
            state.consecutiveBusySamples = min(state.consecutiveBusySamples + 1, 2)
            if state.consecutiveBusySamples == 2 {
                state.quietSince = nil
            }
        }
        simulators[group.id] = state

        guard let since = state.quietSince, let end = state.lastQuietAt else { return 0 }
        return end - since
    }

    private func recommendation(
        for group: GroupObservation, pressure: MemoryPressure?, date: Date, quietTime: TimeInterval
    ) -> Recommendation {
        if let reason = group.activeReason {
            return Recommendation(.keepOpen, reason)
        }

        let age = group.startedAt.map { date.timeIntervalSince($0) }
        let isJob = group.kind == .simulator || group.kind == .project || group.kind == .work
        let settlingTime = group.kind == .simulator ? newSimulatorAge : newWorkAge
        if isJob, let age, (0..<settlingTime).contains(age) {
            let start = age < 60 ? "Yeni başlatıldı" : "\(Int(age / 60)) dakika önce başlatıldı"
            return Recommendation(.wait, "\(start), ölçümler henüz kararlı değil")
        }

        if let reason = group.uncertainty {
            return Recommendation(.uncertain, reason)
        }

        if group.kind == .simulator {
            guard let age else {
                return Recommendation(.uncertain, "Bu oturumun açılış saati doğrulanamadı")
            }
            guard group.idleEligible else {
                return Recommendation(.uncertain, "Cihazdaki etkin işler tam olarak doğrulanamadı")
            }
            if age >= olderSimulatorAge, pressure == .warning || pressure == .critical {
                guard group.cpu != nil else {
                    return Recommendation(.uncertain, "Cihazın CPU ölçümü eksik, düşük etkinlik doğrulanamadı")
                }
                if quietTime >= requiredQuietTime {
                    return Recommendation(.considerClosing, "\(Int(quietTime / 60)) dakikadır bu cihazda etkin iş belirtisi görülmedi")
                }
                let reason = quietTime >= 3
                    ? "\(Int(quietTime)) saniyedir düşük etkinlik gözlendi, karar için 2 dakika gerekiyor"
                    : "Kesintisiz düşük etkinlik gözlemi henüz 2 dakikaya ulaşmadı"
                return Recommendation(.uncertain, reason)
            }
        }

        if pressure == .normal {
            return Recommendation(.noAction, "Sistem bellek baskısı normal")
        }
        if pressure == nil {
            return Recommendation(.uncertain, "Sistem bellek baskısı ölçülemedi")
        }
        if group.kind == .system {
            return Recommendation(.uncertain, "Bu servislerin kullanımı sistem tarafından yönetiliyor")
        }
        return Recommendation(.uncertain, "Bu grubun açık işlere etkisi doğrulanamadı")
    }
}
