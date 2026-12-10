import Foundation
import Testing
@testable import BellekCore

struct CloseBatchTests {
    private let start = Date(timeIntervalSinceReferenceDate: 100_000)

    @Test func onlyExplicitConfirmedTargetsAreDispatchedOnce() async {
        let confirmed = CloseRequest(target: .application(pid: 12, startedAt: start), name: "Editör")
        let unselected = CloseRequest(target: .application(pid: 42, startedAt: start), name: "Tarayıcı")
        let driver = FakeDriver()
        let results = await CloseBatch.execute([confirmed, confirmed], current: { [confirmed, unselected] }) { request in
            await driver.close(request.target)
        }

        #expect(results.count == 1)
        #expect(results.first?.outcome == .closed)
        #expect(await driver.commands == [confirmed.target])
    }

    @Test func restartedTargetsAndNewlyActiveWorkRequireNewApproval() async {
        let simulator = UUID()
        let old = CloseRequest(
            target: .simulator(id: simulator, launcherPID: 15, startedAt: start, deviceSetPath: "/example/Devices"),
            name: "iPhone"
        )
        let rebooted = CloseRequest(
            target: .simulator(id: simulator, launcherPID: 21, startedAt: start + 60, deviceSetPath: "/example/Devices"),
            name: "iPhone"
        )
        let app = CloseRequest(target: .application(pid: 12, startedAt: start), name: "Xcode")
        let nowBuilding = CloseRequest(target: app.target, name: "Xcode", caution: "Derleme sürüyor")
        let driver = FakeDriver()
        let results = await CloseBatch.execute([old, app], current: { [rebooted, nowBuilding] }) { request in
            await driver.close(request.target)
        }

        #expect(results.map(\.outcome) == [.identityChanged, .activityChanged])
        #expect(await driver.commands.isEmpty)
    }

    @Test func elapsedObservationTextDoesNotInvalidateTheSameConcern() async throws {
        let target = CloseTarget.simulator(id: UUID(), launcherPID: 15, startedAt: start, deviceSetPath: "/example/Devices")
        let observation = GroupObservation(
            id: "sim:1", kind: .simulator, name: "iPhone", cpu: 0, startedAt: start,
            idleEligible: true, closeTarget: target
        )
        let first = try #require(AssessedGroup(
            group: observation, recommendation: Recommendation(.uncertain, "54 saniyedir düşük etkinlik gözlendi")
        ).closeRequest)
        let current = try #require(AssessedGroup(
            group: observation, recommendation: Recommendation(.uncertain, "57 saniyedir düşük etkinlik gözlendi")
        ).closeRequest)
        let driver = FakeDriver()
        let results = await CloseBatch.execute([first], current: { [current] }) { request in
            await driver.close(request.target)
        }

        #expect(results.first?.outcome == .closed)
        #expect(await driver.commands == [target])
    }

    @Test func confirmedActiveWorkAndMixedOutcomesRemainExplicit() async {
        let working = CloseRequest(
            target: .application(pid: 99, startedAt: start), name: "Xcode", caution: "Derleme sürüyor"
        )
        let absent = CloseRequest(target: .application(pid: 111, startedAt: start), name: "Editör")
        let driver = FakeDriver(outcome: .pending)
        let results = await CloseBatch.execute([absent, working], current: { [working] }) { request in
            await driver.close(request.target)
        }

        #expect(results.map(\.outcome) == [.unavailable, .pending])
        #expect(await driver.commands == [working.target])
    }

    @Test func acceptsPythonInterpreterNamesAndKeepsBackgroundTargetsDistinct() async throws {
        #expect(CloseTarget.isPythonExecutable("/opt/homebrew/bin/python3.13"))
        #expect(CloseTarget.isPythonExecutable("/Frameworks/Python.app/Contents/MacOS/Python"))
        #expect(CloseTarget.isPythonExecutable("/opt/homebrew/bin/python3.13t"))
        #expect(!CloseTarget.isPythonExecutable("/opt/homebrew/bin/python3-config"))
        #expect(!CloseTarget.isPythonExecutable("python3"))
        let before = CloseTarget.process(pid: 31, startedAt: start, executable: "/opt/homebrew/bin/python3.13")
        let after = CloseTarget.process(pid: 31, startedAt: start + 10, executable: "/opt/homebrew/bin/python3.13")
        let driver = FakeDriver()
        let results = await CloseBatch.execute(
            [CloseRequest(target: before, name: "Python")], current: { [CloseRequest(target: after, name: "Python")] }
        ) { request in
            await driver.close(request.target)
        }
        #expect(results.map(\.outcome) == [.identityChanged])
        #expect(await driver.commands.isEmpty)
    }

    @Test func processCautionSurvivesNormalMemoryPressure() throws {
        let target = CloseTarget.process(pid: 31, startedAt: start, executable: "/opt/homebrew/bin/python3.13")
        let group = GroupObservation(
            id: "python:31", kind: .work, name: "Python", closeTarget: target,
            closeCaution: "Bu süreç durursa bağlı Codex aracı kesilebilir"
        )
        let request = try #require(AssessedGroup(
            group: group, recommendation: Recommendation(.noAction, "Sistem bellek baskısı normal")
        ).closeRequest)
        #expect(request.target.isProcess)
        #expect(request.caution == "Bu süreç durursa bağlı Codex aracı kesilebilir")
        #expect(request.context == "PID 31")
    }

    @Test func queuedTargetIsRevalidatedWhenItsTurnArrives() async {
        let preceding = (21...24).map {
            CloseRequest(target: .application(pid: Int32($0), startedAt: start), name: "Editör")
        }
        let awaiting = CloseRequest(
            target: .application(pid: 25, startedAt: start), name: "Xcode",
            caution: "Derleme sürüyor", cautionIdentity: "build:1"
        )
        let replacementJob = CloseRequest(
            target: awaiting.target, name: awaiting.name,
            caution: awaiting.caution, cautionIdentity: "build:2"
        )
        let prior = preceding + [awaiting]
        let changed = preceding + [replacementJob]
        let driver = FakeDriver()
        let results = await CloseBatch.execute(prior, current: {
            await driver.commands.isEmpty ? prior : changed
        }, onResult: { result in
            await driver.report(result)
        }) { request in
            await driver.close(request.target)
        }

        #expect(results.map(\.outcome) == [.closed, .closed, .closed, .closed, .activityChanged])
        #expect(!(await driver.commands).contains(awaiting.target))
        #expect(await driver.reported.count == 5)
    }

    @Test func unavailableMeasurementAndRenamedActualTargetBlockClosure() async {
        let target = CloseTarget.application(pid: 26, startedAt: start)
        let confirmed = CloseRequest(target: target, name: "ChatGPT", displayGroup: "Codex")
        let changed = CloseRequest(target: target, name: "Codex")
        #expect(CloseBatch.validationFailure(for: confirmed, current: nil) == .unavailable)
        #expect(CloseBatch.validationFailure(for: confirmed, current: [changed]) == .identityChanged)
    }

    private actor FakeDriver {
        private(set) var commands: [CloseTarget] = []
        private(set) var reported: [CloseResult] = []
        private let outcome: CloseOutcome

        init(outcome: CloseOutcome = .closed) {
            self.outcome = outcome
        }

        func close(_ target: CloseTarget) -> CloseOutcome {
            commands.append(target)
            return outcome
        }

        func report(_ result: CloseResult) {
            reported.append(result)
        }
    }
}
