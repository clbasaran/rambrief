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
        var lastBusyAt: TimeInterval?
        var repeatedActivity = false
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
            if let busy = state.lastBusyAt, uptime - busy > 15 { state.repeatedActivity = false }
        } else {
            // One transient spike is tolerated. Repeated bursts invalidate quiet time.
            if let busy = state.lastBusyAt, uptime - busy <= 15 {
                state.quietSince = nil
                state.lastQuietAt = nil
                state.repeatedActivity = true
            }
            state.lastBusyAt = uptime
        }
        simulators[group.id] = state

        guard let since = state.quietSince, let end = state.lastQuietAt else { return 0 }
        return end - since
    }

    private func recommendation(
        for group: GroupObservation, pressure: MemoryPressure?, date: Date, quietTime: TimeInterval
    ) -> Recommendation {
        let language = AppLanguage.current
        if let reason = group.activeReason {
            return Recommendation(.keepOpen, reason)
        }

        let age = group.startedAt.map { date.timeIntervalSince($0) }
        let isJob = group.kind == .simulator || group.kind == .project || group.kind == .work
        let settlingTime = group.kind == .simulator ? newSimulatorAge : newWorkAge
        if isJob, let age, (0..<settlingTime).contains(age) {
            let minutes = Int(age / 60)
            let start = minutes == 0
                ? language.text("Yeni başlatıldı", "Just started")
                : language.text("\(minutes) dakika önce başlatıldı", minutes == 1 ? "Started 1 minute ago" : "Started \(minutes) minutes ago")
            return Recommendation(.wait, language.text("\(start), ölçümler henüz kararlı değil", "\(start). Readings are still settling"))
        }

        if let reason = group.uncertainty {
            return Recommendation(.uncertain, reason)
        }

        if group.kind == .simulator {
            guard let age else {
                return Recommendation(.uncertain, language.text("Bu oturumun açılış saati doğrulanamadı", "Could not verify when this session started"))
            }
            guard group.idleEligible else {
                return Recommendation(.uncertain, language.text("Cihazdaki etkin işler tam olarak doğrulanamadı", "Could not verify all activity on this device"))
            }
            if simulators[group.id]?.repeatedActivity == true {
                return Recommendation(.uncertain, language.text(
                    "CPU etkinliği tekrarlanıyor, cihazın boşta olduğu doğrulanamadı",
                    "Repeated CPU activity prevents confirming that the device is idle"
                ), repeatedActivity: true)
            }
            if age >= olderSimulatorAge, pressure == .warning || pressure == .critical {
                guard group.cpu != nil else {
                    return Recommendation(.uncertain, language.text("Cihazın CPU ölçümü eksik, düşük etkinlik doğrulanamadı", "CPU data is incomplete, so low activity could not be verified"))
                }
                if quietTime >= requiredQuietTime {
                    let minutes = Int(quietTime / 60)
                    return Recommendation(.considerClosing, language.text("\(minutes) dakikadır bu cihazda etkin iş belirtisi görülmedi", "No active work detected on this device for \(minutes) minutes"))
                }
                let reason = quietTime >= 3
                    ? language.text("\(Int(quietTime)) saniyedir düşük etkinlik gözlendi, karar için 2 dakika gerekiyor", "Observed low activity for \(Int(quietTime)) seconds. Two minutes are needed")
                    : language.text("Kesintisiz düşük etkinlik gözlemi henüz 2 dakikaya ulaşmadı", "Two continuous minutes of low activity have yet to be observed")
                return Recommendation(.uncertain, reason)
            }
        }

        if pressure == .normal {
            return Recommendation(.noAction, language.text("Sistem bellek baskısı normal", "System memory pressure is normal"))
        }
        if pressure == nil {
            return Recommendation(.uncertain, language.text("Sistem bellek baskısı ölçülemedi", "Could not measure system memory pressure"))
        }
        if group.kind == .system {
            return Recommendation(.uncertain, language.text("Bu servislerin kullanımı sistem tarafından yönetiliyor", "macOS manages these services"))
        }
        return Recommendation(.uncertain, language.text("Bu grubun açık işlere etkisi doğrulanamadı", "Could not verify how this group affects open work"))
    }
}
