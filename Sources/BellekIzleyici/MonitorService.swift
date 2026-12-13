import BellekCore
import Foundation

actor MonitorService {
    private let sampler = SystemSampler()
    private let closeSampler = SystemSampler()
    private let grouping = Grouping()
    private var engine = RecommendationEngine()
    private var trends = ResourceTrendTracker()
    private var history: [PressurePoint] = []
    private var segment = 0
    private var lastUptime: TimeInterval?
    private var lastPressureWasMissing = false
    private var recentAdvice: [CloseTarget: Recommendation] = [:]
    private var generation = UUID()
    private var lastCompleteGroups: (groups: [AssessedGroup], date: Date, language: AppLanguage)?

    func reset(for generation: UUID) async {
        guard self.generation != generation else { return }
        self.generation = generation
        engine.reset()
        trends.reset()
        segment += 1
        recentAdvice.removeAll()
        lastUptime = nil
        lastPressureWasMissing = false
        await sampler.reset()
    }

    func read(
        projectPaths: [String], quittableApplications: Set<Int32>, for generation: UUID, language: AppLanguage
    ) async -> MonitorReading? {
        guard self.generation == generation, !Task.isCancelled else { return nil }
        let snapshot = await AppLanguage.$current.withValue(language) { await sampler.sample() }
        guard self.generation == generation, !Task.isCancelled else { return nil }

        return AppLanguage.$current.withValue(language) {
            makeReading(snapshot, projectPaths: projectPaths, quittableApplications: quittableApplications, language: language)
        }
    }

    func makeReading(
        _ snapshot: RawSnapshot, projectPaths: [String], quittableApplications: Set<Int32>, language: AppLanguage
    ) -> MonitorReading {
        if snapshot.suspendedSincePreviousSample {
            engine.reset()
            trends.reset()
            segment += 1
        } else if let lastUptime, !(0...RecommendationEngine.maximumSampleGap).contains(snapshot.uptime - lastUptime) {
            segment += 1
        }
        lastUptime = snapshot.uptime

        history.removeAll {
            let age = snapshot.date.timeIntervalSince($0.date)
            return age < 0 || age > 300
        }
        if let pressure = snapshot.pressure {
            if lastPressureWasMissing { segment += 1 }
            if history.last?.date == snapshot.date { history.removeLast() }
            history.append(PressurePoint(date: snapshot.date, pressure: pressure, segment: segment))
            if history.count > 101 { history.removeFirst(history.count - 101) }
        }
        lastPressureWasMissing = snapshot.pressure == nil

        let complete = snapshot.processListStatus == .complete
        let cachedGroups = lastCompleteGroups.flatMap { $0.language == language ? $0 : nil }
        let hasPartialGroups = snapshot.processListStatus == .partial && cachedGroups == nil
        let observations = complete || hasPartialGroups ? grouping.groups(
            in: snapshot, projectPaths: projectPaths, quittableApplications: complete ? quittableApplications : []
        ) : []
        let change = trends.observe(complete ? observations : [], memory: snapshot.memoryDetails, uptime: snapshot.uptime)
        if !complete { engine.reset() }
        let displayedGroups: [AssessedGroup]
        let groupsSampledAt: Date?
        if complete || hasPartialGroups {
            displayedGroups = engine.assess(
                observations, pressure: snapshot.pressure, date: snapshot.date, uptime: snapshot.uptime
            ).map { AssessedGroup(group: $0.group, recommendation: $0.recommendation, memoryChange: change.groups[$0.id]) }
            groupsSampledAt = snapshot.date
            if complete { lastCompleteGroups = (displayedGroups, snapshot.date, language) }
        } else {
            displayedGroups = cachedGroups?.groups ?? []
            groupsSampledAt = cachedGroups?.date
        }
        recentAdvice.removeAll(keepingCapacity: true)
        if complete {
            for item in displayedGroups where item.group.kind == .simulator {
                if let target = item.group.closeTarget { recentAdvice[target] = item.recommendation }
            }
        }
        let coverage = ProcessCoverage(
            total: snapshot.processes.count, ramMeasured: snapshot.processes.count { $0.footprint != nil },
            cpuMeasured: snapshot.processes.count { $0.cpu != nil }
        )
        return MonitorReading(
            date: snapshot.date, pressure: snapshot.pressure, physicalMemory: snapshot.physicalMemory,
            compressedMemory: snapshot.compressedMemory, swapUsed: snapshot.swapUsed, history: history,
            groups: displayedGroups,
            simulatorInventoryAvailable: snapshot.simulatorInventoryAvailable,
            memoryDetails: snapshot.memoryDetails, systemCPU: snapshot.systemCPU, swapActivity: change.swap,
            processList: ProcessListReading(status: snapshot.processListStatus, coverage: coverage, groupsSampledAt: groupsSampledAt),
            simulatorInventoryStatus: snapshot.simulatorInventoryStatus
        )
    }

    func freshCloseRequests(
        projectPaths: [String], quittableApplications: Set<Int32>, language: AppLanguage
    ) async -> [CloseRequest]? {
        guard !Task.isCancelled else { return nil }
        let snapshot = await AppLanguage.$current.withValue(language) { await closeSampler.sample(forClose: true) }
        guard snapshot.processListStatus == .complete, !Task.isCancelled else { return nil }
        return AppLanguage.$current.withValue(language) {
            let observations = grouping.groups(
                in: snapshot, projectPaths: projectPaths, quittableApplications: quittableApplications
            )
            return validatedRequests(observations, snapshot: snapshot)
        }
    }

    func validatedRequests(_ observations: [GroupObservation], snapshot: RawSnapshot) -> [CloseRequest] {
        // A separate close sampler has no continuous CPU baseline. Only reuse the
        // monitor's decision for the same boot and keep fresh activity evidence.
        var detector = RecommendationEngine()
        let fresh = detector.assess(observations, pressure: snapshot.pressure, date: snapshot.date, uptime: snapshot.uptime)
        return fresh.compactMap { item in
            guard let target = item.group.closeTarget, target.isSimulator else { return item.closeRequest }
            guard let lastUptime, abs(snapshot.uptime - lastUptime) <= RecommendationEngine.maximumSampleGap,
                  let advice = recentAdvice[target] else { return nil }
            guard item.group.idleEligible, item.group.activeReason == nil, item.group.uncertainty == nil,
                  advice.action != .keepOpen else { return item.closeRequest }
            return AssessedGroup(group: item.group, recommendation: advice).closeRequest
        }
    }
}
