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
    private var generation = UUID()
    private var lastCompleteGroups: (groups: [AssessedGroup], date: Date)?

    func reset(for generation: UUID) async {
        self.generation = generation
        engine.reset()
        trends.reset()
        segment += 1
        lastUptime = nil
        lastPressureWasMissing = false
        await sampler.reset()
    }

    func read(
        projectPaths: [String], quittableApplications: Set<Int32>, for generation: UUID
    ) async -> MonitorReading? {
        guard self.generation == generation, !Task.isCancelled else { return nil }
        let snapshot = await sampler.sample()
        guard self.generation == generation, !Task.isCancelled else { return nil }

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
        let hasPartialGroups = snapshot.processListStatus == .partial && lastCompleteGroups == nil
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
            if complete { lastCompleteGroups = (displayedGroups, snapshot.date) }
        } else {
            displayedGroups = lastCompleteGroups?.groups ?? []
            groupsSampledAt = lastCompleteGroups?.date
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

    func freshCloseRequests(projectPaths: [String], quittableApplications: Set<Int32>) async -> [CloseRequest]? {
        guard !Task.isCancelled else { return nil }
        let snapshot = await closeSampler.sample(forClose: true)
        guard snapshot.processListStatus == .complete, !Task.isCancelled else { return nil }
        let observations = grouping.groups(
            in: snapshot, projectPaths: projectPaths, quittableApplications: quittableApplications
        )
        var detector = RecommendationEngine()
        return detector.assess(observations, pressure: snapshot.pressure, date: snapshot.date, uptime: snapshot.uptime)
            .compactMap(\.closeRequest)
    }
}
