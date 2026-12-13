import Foundation

public struct ProcessIdentity: Hashable, Sendable {
    public let pid: Int32
    public let startedAt: Date?

    public init(pid: Int32, startedAt: Date?) {
        self.pid = pid
        self.startedAt = startedAt
    }
}

public enum GroupKind: Sendable {
    case simulator, application, project, work, system
}

public enum GroupIcon: Sendable {
    case application(bundleIdentifier: String?, executable: String?)
    case simulator, code, video, terminal, system
}

public struct ProcessCoverage: Sendable {
    public let total: Int
    public let ramMeasured: Int
    public let cpuMeasured: Int

    public init(total: Int, ramMeasured: Int, cpuMeasured: Int) {
        self.total = total
        self.ramMeasured = ramMeasured
        self.cpuMeasured = cpuMeasured
    }
}

public struct GroupMember: Identifiable, Sendable {
    public let pid: Int32?
    public let id: String
    public let name: String
    public let detail: String?
    public let footprint: UInt64?
    public let cpu: Double?
    public let children: [GroupMember]
    public let coverage: ProcessCoverage?

    public init(
        id: String, name: String, pid: Int32? = nil, detail: String? = nil, footprint: UInt64? = nil,
        cpu: Double? = nil, children: [GroupMember] = [], coverage: ProcessCoverage? = nil
    ) {
        self.id = id
        self.name = name
        self.pid = pid
        self.detail = detail
        self.footprint = footprint
        self.cpu = cpu
        self.children = children
        self.coverage = coverage
    }
}

public struct GroupObservation: Identifiable, Sendable {
    public let id: String
    public let kind: GroupKind
    public let name: String
    public let subtitle: String?
    public let icon: GroupIcon
    public let footprint: UInt64?
    public let inaccessibleCount: Int
    public let cpu: Double?
    public let members: [GroupMember]
    public let evidence: [String]
    public let startedAt: Date?
    public let activeReason: String?
    public let uncertainty: String?
    public let idleEligible: Bool
    public let projectNames: [String]
    public let closeTarget: CloseTarget?
    public let closeCaution: String?
    public let coverage: ProcessCoverage?
    public let closeDisplayName: String?
    public let activityIdentity: String?
    public let closeUnavailableReason: String?
    public let memberIdentities: Set<ProcessIdentity>?
    public let closeRiskIdentity: String?

    public init(
        id: String, kind: GroupKind, name: String, subtitle: String? = nil,
        icon: GroupIcon = .system, footprint: UInt64? = nil, inaccessibleCount: Int = 0,
        cpu: Double? = nil, members: [GroupMember] = [], evidence: [String] = [],
        startedAt: Date? = nil, activeReason: String? = nil, uncertainty: String? = nil,
        idleEligible: Bool = false, projectNames: [String] = [], coverage: ProcessCoverage? = nil,
        closeTarget: CloseTarget? = nil, closeCaution: String? = nil, closeDisplayName: String? = nil,
        activityIdentity: String? = nil, closeUnavailableReason: String? = nil,
        memberIdentities: Set<ProcessIdentity>? = nil, closeRiskIdentity: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.subtitle = subtitle
        self.icon = icon
        self.footprint = footprint
        self.inaccessibleCount = inaccessibleCount
        self.cpu = cpu
        self.members = members
        self.evidence = evidence
        self.startedAt = startedAt
        self.activeReason = activeReason
        self.uncertainty = uncertainty
        self.idleEligible = idleEligible
        self.projectNames = projectNames
        self.closeTarget = closeTarget
        self.closeCaution = closeCaution
        self.coverage = coverage
        self.closeDisplayName = closeDisplayName
        self.activityIdentity = activityIdentity
        self.closeUnavailableReason = closeUnavailableReason
        self.memberIdentities = memberIdentities
        self.closeRiskIdentity = closeRiskIdentity
    }
}

public enum RecommendationAction: CaseIterable, Hashable, Sendable {
    case keepOpen, wait, uncertain, considerClosing, noAction

    public var title: String { title(in: AppLanguage.current) }

    public func title(in language: AppLanguage) -> String {
        switch self {
        case .keepOpen: language.text("Açık bırak", "Keep open")
        case .wait: language.text("Bekle", "Wait")
        case .uncertain: language.text("Belirsiz", "Uncertain")
        case .considerClosing: language.text("Kapatmayı düşünebilirsin", "Consider closing")
        case .noAction: language.text("Müdahale gerekmiyor", "No action needed")
        }
    }
}

public struct Recommendation: Sendable {
    public let action: RecommendationAction
    public let reason: String

    public let repeatedActivity: Bool

    public init(_ action: RecommendationAction, _ reason: String, repeatedActivity: Bool = false) {
        self.repeatedActivity = repeatedActivity
        self.action = action
        self.reason = reason
    }
}

public struct AssessedGroup: Identifiable, Sendable {
    public var id: String { group.id }
    public let group: GroupObservation
    public let recommendation: Recommendation
    public let memoryChange: MemoryChange?

    public init(group: GroupObservation, recommendation: Recommendation, memoryChange: MemoryChange? = nil) {
        self.group = group
        self.recommendation = recommendation
        self.memoryChange = memoryChange
    }

    public var closeRequest: CloseRequest? { closeRequest(in: AppLanguage.current) }

    public func closeRequest(in language: AppLanguage) -> CloseRequest? {
        guard let target = group.closeTarget else { return nil }
        let caution: String?
        switch recommendation.action {
        case .keepOpen, .wait, .uncertain:
            caution = recommendation.reason
        case .considerClosing, .noAction:
            caution = nil
        }
        var labels = [group.subtitle].compactMap { $0 } + Array(group.projectNames.prefix(2))
        switch target {
        case let .application(pid, _), let .process(pid, _, _):
            if group.subtitle?.contains("PID \(pid)") != true { labels.append("PID \(pid)") }
        case let .simulator(id, _, _, _):
            let shortID = String(id.uuidString.prefix(8))
            if group.subtitle?.contains(shortID) != true {
                labels.append(language.text("Cihaz \(shortID)", "Device \(shortID)"))
            }
        }
        let actionName = group.closeDisplayName ?? group.name
        let activityCaution = group.uncertainty
        let cautions = [group.closeCaution, caution, activityCaution].compactMap { $0 }
        let cautionText = cautions.enumerated().compactMap { index, text in
            cautions[..<index].contains(text) ? nil : text
        }.joined(separator: "\n")
        let risk = group.closeRiskIdentity ?? [
            group.closeCaution.map { "scope:\($0)" },
            group.activeReason.map { "active:\($0)" }, group.uncertainty.map { "uncertain:\($0)" }
        ].compactMap { $0 }.joined(separator: "\n")
        let cautionKey = [risk, recommendation.repeatedActivity ? "cpu:repeated" : "", group.activityIdentity.map { "job:\($0)" } ?? ""]
            .filter { !$0.isEmpty }.joined(separator: "\n")
        return CloseRequest(
            target: target, name: actionName, action: recommendation.action, context: labels.isEmpty ? nil : labels.joined(separator: ", "),
            caution: cautionText.isEmpty ? nil : cautionText, cautionIdentity: cautionKey,
            displayGroup: actionName == group.name ? nil : group.name
        )
    }
}

public struct PressurePoint: Identifiable, Sendable {
    public var id: Date { date }
    public let date: Date
    public let pressure: MemoryPressure
    public let segment: Int

    public init(date: Date, pressure: MemoryPressure, segment: Int = 0) {
        self.date = date
        self.pressure = pressure
        self.segment = segment
    }
}

public enum MonitoringState: Equatable, Sendable {
    case live, refreshing, paused
}

public struct MonitorReading: Sendable {
    public let date: Date
    public let pressure: MemoryPressure?
    public let physicalMemory: UInt64
    public let compressedMemory: UInt64?
    public let swapUsed: UInt64?
    public let history: [PressurePoint]
    public let groups: [AssessedGroup]
    public let simulatorInventoryAvailable: Bool
    public let memoryDetails: SystemMemoryDetails?
    public let systemCPU: Double?
    public let swapActivity: SwapActivity?
    public let processList: ProcessListReading
    public let simulatorInventoryStatus: SimulatorInventoryStatus

    public init(
        date: Date, pressure: MemoryPressure?, physicalMemory: UInt64, compressedMemory: UInt64?,
        swapUsed: UInt64?, history: [PressurePoint], groups: [AssessedGroup], simulatorInventoryAvailable: Bool,
        memoryDetails: SystemMemoryDetails? = nil, systemCPU: Double? = nil, swapActivity: SwapActivity? = nil,
        processList: ProcessListReading = .unavailable, simulatorInventoryStatus: SimulatorInventoryStatus = .current
    ) {
        self.date = date
        self.pressure = pressure
        self.physicalMemory = physicalMemory
        self.compressedMemory = compressedMemory
        self.swapUsed = swapUsed
        self.history = history
        self.groups = groups
        self.simulatorInventoryAvailable = simulatorInventoryAvailable
        self.memoryDetails = memoryDetails
        self.systemCPU = systemCPU
        self.swapActivity = swapActivity
        self.processList = processList
        self.simulatorInventoryStatus = simulatorInventoryStatus
    }
}
