import Testing
import SwiftUI
import BellekCore
@testable import BellekIzleyici

@MainActor
struct FlowTests {
    let id = UUID().uuidString
    let start = Date(timeIntervalSinceReferenceDate: 100_000)

    func sample(_ second: Double, cpu: Double = 0, status: ProcessListStatus = .complete) -> RawSnapshot {
        let launcher = RawProcess(pid: 10, startedAt: start, name: "launchd_sim", footprint: 12, cpu: 0, simulatorID: id)
        let board = RawProcess(pid: 123, parentPID: 10, startedAt: start + 1, name: "SpringBoard",
                               executable: "/RuntimeRoot/SpringBoard", footprint: 10, cpu: cpu)
        let device = RawSimulator(id: id, name: "iPhone", runtime: "iOS", deviceSetPath: "/Test")
        return RawSnapshot(date: start + 54000 + second, uptime: 54000 + second, pressure: .warning,
                           processes: [launcher, board], simulators: [device], processListStatus: status)
    }

    @Test func monitorAdviceSurvivesFreshScanAndRejectsNewActivity() async throws {
        let service = MonitorService()
        var confirmed: CloseRequest?
        for second in stride(from: 0, through: 126, by: 3) {
            let snapshot = sample(Double(second), cpu: second > 120 ? 95 : 0)
            let reading = await service.makeReading(snapshot, projectPaths: [], quittableApplications: [], language: .turkish)
            guard second >= 120 else { continue }
            let request = try #require(reading.groups.first?.closeRequest)
            if second == 120 { confirmed = request }
            let approved = try #require(confirmed)
            #expect(approved.action == .considerClosing)
            let groups = Grouping().groups(in: snapshot, projectPaths: [])
            let live = await service.validatedRequests(groups, snapshot: snapshot)
            #expect(CloseBatch.validationFailure(for: approved, current: live) == (second == 126 ? .activityChanged : nil))
            #expect(CloseBatch.validationFailure(for: request, current: live) == nil)
        }
        let partial = await service.makeReading(sample(129, status: .partial), projectPaths: [], quittableApplications: [], language: .turkish)
        let dashboard = Dashboard(reading: partial, projectNames: [], addProject: {}, removeProject: { _ in })
        #expect(!dashboard.currentProcessList)
        #expect(partial.processList.groupsSampledAt == sample(126).date)
        let stale = await service.validatedRequests(partial.groups.map(\.group), snapshot: sample(129))
        #expect(stale.isEmpty)
    }

    @Test func visibilityAndLanguage() {
        let model = MonitorModel()
        model.setVisible(true)
        let token = model.generation
        model.setVisible(false)
        #expect(model.monitoringState == .paused)
        #expect(model.generation != token)
        model.setVisible(true)
        #expect(model.monitoringState == .refreshing)
        model.setAwake(false)
        #expect(model.monitoringState == .paused)
        #expect(AppLanguage.initial(preferred: ["tr-TR"]) == .turkish)
        #expect(AppLanguage.initial(preferred: ["fr", "tr"]) == .english)
        #expect(AppLanguage.initial(preferred: []) == .english)
    }

    @Test func exactNestedPIDAndGrowthReasons() {
        let child = GroupMember(id: "ff", name: "FFmpeg", pid: 1234)
        let job = GroupMember(id: "job", name: "Export", children: [child])
        let group = GroupObservation(id: "host", kind: .application, name: "Codex", footprint: 200, members: [job],
                                     closeTarget: .application(pid: 5, startedAt: start),
                                     memberIdentities: [ProcessIdentity(pid: 5, startedAt: start)])
        #expect(WorkSearch.match(group, "123", .english) == nil)
        #expect(WorkSearch.match(group, "PID 1234", .english) == "FFmpeg · PID 1234 → Close target: Codex")
        #expect(WorkSearch.match(group, "ffmpeg", .turkish)?.contains("Codex") == true)
        func reason(_ item: GroupObservation, _ basis: MemoryChangeBasis? = nil) -> GrowthNotice? {
            GrowthNotice.reason([AssessedGroup(group: item, recommendation: Recommendation(.noAction, ""),
                memoryChange: basis.map { MemoryChange(bytes: 1, observedFor: 20, basis: $0) })])
        }
        #expect(reason(group) == .waiting)
        #expect(reason(group, .comparable) == nil)
        #expect(reason(group, .membershipChanged) == .changed)
        #expect(reason(group, .unverified) == .missing)
        #expect(reason(GroupObservation(id: "s", kind: .system, name: "System")) == .system)
    }

    @Test func overlappingReviewsAndTimeout() async throws {
        let targets = (1...14).map { CloseRequest(target: .application(pid: Int32($0), startedAt: start), name: "App", action: .keepOpen) }
        let first = CloseReview(plan: CloseReviewPlan(selected: targets, current: Array(targets.prefix(3)), inScope: Set(targets.map(\.id))))
        first.remove(targets[2].id)
        first.excludeMissing([targets[0].id])
        #expect(first.plan.missing.count == 12)
        #expect(first.activeCount == 1)
        #expect(first.requests == [targets[0]])
        #expect(first.begin())
        let results = await CloseBatch.execute(first.requests, current: { targets }, using: { _ in .pending })
        first.complete(results)
        var history = ReviewHistory()
        history.add(first)
        for target in targets.dropFirst() {
            let next = CloseReview(plan: CloseReviewPlan(selected: [target], current: targets, inScope: [target.id]))
            #expect(next.begin())
            next.complete([CloseResult(request: target, outcome: .closed)])
            history.add(next)
        }
        #expect(history.reviews.count == 11)
        #expect(history.reviews.last === first)
        #expect(NativeCloseDriver.commandStatus(elapsed: .seconds(24)) == .pending)
        #expect(NativeCloseDriver.commandStatus(elapsed: .seconds(25)) == .simulatorTimedOut)
        first.reconcile(CloseResult(request: targets[0], outcome: .closed))
        history.add(first)
        #expect(history.reviews.count == 10)
        #expect(history.reviews.first?.hasClosedTargets == true)
    }

    @Test func reviewSheetRendersInBothLanguages() {
        _ = NSApplication.shared
        let request = CloseRequest(target: .application(pid: 10, startedAt: start), name: "Example", action: .keepOpen)
        let review = CloseReview(plan: CloseReviewPlan(selected: [request], current: [request], inScope: [request.id]))
        let sheet = CloseReviewSheet(review: review, canSubmit: true, eligibleForRetry: [], palette: ConsolePalette(dark: false),
                                     submit: { _, _ in [] }, remove: review.remove, retry: { _ in }, checkStatus: { _ in })
        let host = NSHostingView(rootView: sheet.environment(\.appLanguage, .english))
        #expect(host.fittingSize.height > 100)
        host.rootView = sheet.environment(\.appLanguage, .turkish)
        #expect(host.fittingSize.width >= 500)
    }

    #if DEBUG
    @Test func stalledCommandCannotDispatchAgain() async {
        let device = UUID()
        let target = CloseTarget.simulator(id: device, launcherPID: Int32.max, startedAt: start, deviceSetPath: "/Test")
        let driver = NativeCloseDriver(stalled: target, elapsed: .seconds(30))
        #expect(await driver.checkPending(target) == .simulatorTimedOut)
        #expect(await driver.close(target) { .failed } == .simulatorTimedOut)
        let restarted = CloseTarget.simulator(id: device, launcherPID: Int32.max - 1, startedAt: start + 1, deviceSetPath: "/Test")
        #expect(await driver.close(restarted) { .failed } == .unavailable)
    }
    #endif

    @Test func sharesScansOnlyWithinWave() async {
        actor Scans {
            var count = 0
            func increment() { count += 1 }
        }
        let counter = Scans()
        let requests = (1...9).map { CloseRequest(target: .application(pid: Int32($0), startedAt: start), name: "Example") }
        let results = await CloseBatch.execute(requests, current: {
            await counter.increment()
            return requests
        }, using: { _ in .closed })
        #expect(results.count == 9)
        #expect(await counter.count == 3)
    }
}
