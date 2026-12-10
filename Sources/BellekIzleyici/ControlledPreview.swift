#if DEBUG
import BellekCore
import Foundation
import SwiftUI

struct ControlledPreviewWindow: View {
    let language: AppLanguage
    @State private var reading: MonitorReading

    init(language: AppLanguage = .turkish) {
        self.language = language
        _reading = State(initialValue: ControlledPreview.reading(in: language))
    }

    var body: some View {
        Dashboard(
            reading: reading,
            projectNames: DashboardFormat.projectFolderLabels(language == .turkish
                ? ["/örnek/mobil/Arayüz", "/örnek/web/Arayüz"]
                : ["/sample/mobile/Interface", "/sample/web/Interface"]),
            addProject: {}, removeProject: { _ in },
            closeGroups: close, checkPending: { _ in .closed }
        )
        .onChange(of: language) { _, language in
            reading = ControlledPreview.reading(in: language)
        }
    }

    private func close(
        _ confirmed: [CloseRequest], onResult: @escaping @MainActor @Sendable (CloseResult) -> Void
    ) async -> [CloseResult] {
        let results = await ControlledPreview.close(confirmed, onResult: onResult)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(900))
            reading = ControlledPreview.sampleAfterClose(reading)
            if results.contains(where: { $0.outcome.isPending }) {
                try? await Task.sleep(for: .seconds(3))
                reading = ControlledPreview.sampleAfterClose(reading)
            }
        }
        return results
    }
}

enum ControlledPreview {
    static let enabled = CommandLine.arguments.contains("--validation-preview")
    static let light = CommandLine.arguments.contains("--validation-light")

    static func close(
        _ confirmed: [CloseRequest], onResult: @escaping @MainActor @Sendable (CloseResult) -> Void
    ) async -> [CloseResult] {
        var results: [CloseResult] = []
        for request in confirmed {
            try? await Task.sleep(for: .milliseconds(300))
            let outcome: CloseOutcome
            if request.target.isProcess { outcome = .processPending }
            else { outcome = request.target.isSimulator ? .closed : .pending }
            let result = CloseResult(request: request, outcome: outcome)
            results.append(result)
            await onResult(result)
        }
        return results
    }

    static func sampleAfterClose(_ prior: MonitorReading) -> MonitorReading {
        let now = Date()
        return MonitorReading(
            date: now, pressure: .normal, physicalMemory: prior.physicalMemory,
            compressedMemory: 2_904_019_200, swapUsed: prior.swapUsed, history: prior.history,
            groups: prior.groups, simulatorInventoryAvailable: true,
            memoryDetails: SystemMemoryDetails(
                usedEstimate: 42_800_000_000, wiredBytes: 5_100_000_000, fileBackedBytes: 3_400_000_000,
                swapInBytes: 6_221_000_100, swapOutBytes: 3_932_000_500
            ),
            systemCPU: 38, swapActivity: prior.swapActivity,
            processList: ProcessListReading(status: .complete, coverage: prior.processList.coverage, groupsSampledAt: now)
        )
    }

    private static func simulatorTarget(_ uuid: String, pid: Int32, startedAt: Date) -> CloseTarget {
        .simulator(id: UUID(uuidString: uuid)!, launcherPID: pid, startedAt: startedAt, deviceSetPath: "/kontrollu-ornek")
    }

    static func reading(in language: AppLanguage) -> MonitorReading {
        AppLanguage.$current.withValue(language) { makeReading(language: language) }
    }

    private static func makeReading(language: AppLanguage) -> MonitorReading {
        let now = Date()
        let bootTimeEvidence = language.text("Cihazın açılış saati doğrulandı", "The device’s boot time was verified")
        let codexEvidence = language.text("Codex bağlantısı süreç ağacından doğrulandı", "The process tree confirms the link to Codex")
        let old = GroupObservation(
            id: "preview-active", kind: .simulator, name: "iPhone 13 mini",
            subtitle: "iOS 18.6", icon: .simulator, footprint: 2_523_201_536, cpu: 6.4,
            members: [
                GroupMember(id: "runner", name: "XCTest Runner", detail: language.text("Cihaz kimliği eşleşti", "The device ID matched"),
                            footprint: 742_391_808, cpu: 5.1),
                GroupMember(id: "springboard-old", name: "SpringBoard", footprint: 268_435_456, cpu: 0.2)
            ],
            evidence: [language.text("Cihaz kimliği test oturumuyla eşleşti", "The device ID matches the test session")],
            startedAt: now.addingTimeInterval(-15 * 3_600),
            activeReason: language.text("Kıyı projesinin XCTest oturumu bu cihazda çalışıyor", "The Kıyı project’s XCTest session is running on this device"),
            projectNames: ["Kıyı"],
            closeTarget: simulatorTarget("A1901602-8C15-46C7-9FA1-F46EFF317512", pid: 110, startedAt: now - 15 * 3_600)
        )
        let recent = GroupObservation(
            id: "preview-new", kind: .simulator, name: "iPhone 17 Pro Max",
            subtitle: "iOS 27.2", icon: .simulator, footprint: 1_278_541_824, cpu: 0.4,
            members: [GroupMember(id: "springboard-new", name: "SpringBoard", footprint: 233_832_448, cpu: 0.2)],
            evidence: [bootTimeEvidence], startedAt: now.addingTimeInterval(-120), idleEligible: true,
            closeTarget: simulatorTarget("E3B5C6E2-D37F-46E1-ADE4-421269977208", pid: 120, startedAt: now - 120)
        )
        let idle = GroupObservation(
            id: "preview-idle", kind: .simulator, name: "iPhone 15",
            subtitle: "iOS 18.6", icon: .simulator, footprint: 5_892_000_000, cpu: 0.1,
            members: [GroupMember(id: "springboard-idle", name: "SpringBoard", footprint: 224_000_000, cpu: 0.1)],
            evidence: [bootTimeEvidence], startedAt: now.addingTimeInterval(-3 * 3_600), idleEligible: true,
            closeTarget: simulatorTarget("8B50B7E4-F6CC-484C-8EDF-373869412465", pid: 130, startedAt: now - 3 * 3_600)
        )
        let build = GroupObservation(
            id: "preview-xcode", kind: .application, name: "Xcode",
            icon: .application(bundleIdentifier: "com.apple.dt.Xcode", executable: nil),
            footprint: 4_300_000_000, cpu: 182,
            evidence: [language.text("Proje yolu xcodebuild komutundaki çalışma alanıyla eşleşti",
                                     "The project path matches the workspace passed to xcodebuild")],
            startedAt: now.addingTimeInterval(-800), activeReason: language.text("Kıyı projesinin derlemesi sürüyor", "The Kıyı project is building"),
            projectNames: ["Kıyı"], coverage: ProcessCoverage(total: 5, ramMeasured: 5, cpuMeasured: 5),
            closeTarget: .application(pid: 140, startedAt: now - 800)
        )
        let codex = GroupObservation(
            id: "preview-codex", kind: .application, name: "Codex",
            icon: .application(bundleIdentifier: nil, executable: nil), footprint: 2_420_000_000, cpu: 2.2,
            evidence: [language.text("Codex işleri ChatGPT uygulamasının süreç ağacında", "Codex jobs are in the ChatGPT process tree")],
            startedAt: now - 630,
            closeTarget: .application(pid: 145, startedAt: now - 630),
            closeCaution: language.text("ChatGPT’nin diğer pencereleri ve etkin işleri de etkilenebilir",
                                        "Other ChatGPT windows and active jobs may also be affected"),
            closeDisplayName: "ChatGPT"
        )

        let python = GroupObservation(
            id: "preview-python", kind: .work, name: "Python",
            subtitle: language.text("Codex MCP süreci, PID 150", "Codex MCP process, PID 150"),
            icon: .terminal, footprint: 161_480_704, cpu: 0.2,
            evidence: [codexEvidence], startedAt: now - 800,
            closeTarget: .process(pid: 150, startedAt: now - 800, executable: "/kontrollu-ornek/python3"),
            closeCaution: language.text("Bu süreç durursa bağlı Codex aracı ve devam eden araç çağrısı kesilebilir",
                                        "Stopping this process may interrupt its Codex tool and any call in progress")
        )

        let secondPython = GroupObservation(
            id: "preview-python-secondary", kind: .work, name: "Python",
            subtitle: language.text("Codex arka plan süreci, PID 151", "Codex background process, PID 151"),
            icon: .terminal, footprint: 103_809_024, cpu: 0,
            evidence: [codexEvidence], startedAt: now - 780,
            closeTarget: .process(pid: 151, startedAt: now - 780, executable: "/kontrollu-ornek/python3"),
            closeCaution: language.text("Bu süreç durursa onu kullanan Codex işi kesilebilir",
                                        "Stopping this process may interrupt the Codex job using it")
        )

        var engine = RecommendationEngine()
        var assessed: [AssessedGroup] = []
        for offset in stride(from: -120.0, through: 0, by: 3) {
            assessed = engine.assess([old, recent, idle, build, codex, python, secondPython], pressure: .warning, date: now + offset, uptime: 1_000 + offset)
        }
        let history = stride(from: -60.0, through: 0, by: 3).compactMap { offset -> PressurePoint? in
            guard !(-32...(-25)).contains(offset) else { return nil }
            return PressurePoint(date: now + offset, pressure: offset < -45 ? .normal : .warning, segment: offset < -32 ? 0 : 1)
        }

        return MonitorReading(
            date: now, pressure: .warning, physicalMemory: 48 * 1_073_741_824,
            compressedMemory: 3_004_019_200, swapUsed: 201_326_592, history: history,
            groups: assessed.map {
                AssessedGroup(
                    group: $0.group, recommendation: $0.recommendation,
                    memoryChange: $0.id == build.id ? MemoryChange(bytes: 790_000_000, observedFor: 57) : nil
                )
            },
            simulatorInventoryAvailable: true,
            memoryDetails: SystemMemoryDetails(
                usedEstimate: 43_100_000_000, wiredBytes: 5_100_000_000, fileBackedBytes: 3_400_000_000,
                swapInBytes: 6_221_000_100, swapOutBytes: 3_932_000_500
            ),
            systemCPU: 44,
            swapActivity: SwapActivity(inBytes: 12_582_912, outBytes: 83_886_080, observedFor: 57),
            processList: ProcessListReading(
                status: .complete, coverage: ProcessCoverage(total: 19, ramMeasured: 18, cpuMeasured: 17),
                groupsSampledAt: now
            )
        )
    }
}
#endif
