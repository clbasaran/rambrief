import Darwin
import Foundation
import Testing
@testable import BellekCore

struct GroupingTests {
    private let clock = Date(timeIntervalSinceReferenceDate: 100_000)
    private let firstID = "0ADAF77A-11DD-4771-952B-D1EDD045CD0D"
    private let secondID = "CD41FAF0-6B4D-403C-AE06-BDFE2BDDD948"

    @Test func sameModelDevicesKeepTheirOwnProcessesAndTestEvidence() throws {
        let groups = group(deviceProcesses + [
            process(14, "xcodebuild", arguments: ["test", "-destination", "id=\(firstID)"])
        ], devices: devices)

        let simulators = groups.filter { $0.kind == .simulator }
        #expect(simulators.count == 2)
        #expect(Set(simulators.map(\.id)).count == 2)

        let first = try #require(simulators.first { $0.id.contains(firstID) })
        let second = try #require(simulators.first { $0.id.contains(secondID) })
        #expect(first.footprint == 2_000)
        #expect(second.footprint == 2_000)
        #expect(first.subtitle?.contains(String(firstID.prefix(8))) == true)
        #expect(second.subtitle?.contains(String(secondID.prefix(8))) == true)
        #expect(first.members.contains { $0.name == "SpringBoard" && $0.detail == "PID 11" })
        #expect(second.members.contains { $0.name == "SpringBoard" && $0.detail == "PID 13" })
        #expect(first.activeReason?.contains("Xcode testi") == true)
        #expect(second.activeReason == nil)
        #expect(second.idleEligible)
    }

    @Test func unknownOrMultipleXcodeDestinationsCannotConfirmDeviceActivity() {
        let arguments = [
            ["build"],
            ["test", "-destination", "id=\(firstID)", "-destination", "id=\(secondID)"]
        ]
        for args in arguments {
            let groups = group(deviceProcesses + [process(14, "xcodebuild", arguments: args)], devices: devices)
            let simulators = groups.filter { $0.kind == .simulator }
            #expect(simulators.allSatisfy { $0.activeReason == nil && $0.uncertainty != nil && !$0.idleEligible })
            #expect(simulators.compactMap(\.footprint).reduce(0, +) == 4_000)
        }
    }

    @Test func codexVideoIsSeparateAndCwdDistinguishesUnrelatedNodeProjects() throws {
        let groups = group([
            process(20, "ChatGPT", path: "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT"),
            process(21, "codex", parent: 20,
                    path: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"),
            process(22, "ffmpeg", parent: 21, cwd: "/projects/Sun", arguments: ["-i", "(girdi)", "output.mp4"]),
            process(23, "AudioWorker", parent: 22),
            process(24, "node", cwd: "/projects/Moon"),
            process(25, "node", cwd: "/projects/Star")
        ])
        let codex = try #require(groups.first { $0.name == "Codex" })
        let video = try #require(codex.members.first { $0.name == "Video dışa aktarımı" })
        let interface = try #require(codex.members.first { $0.name == "Arayüz ve yardımcılar" })
        #expect(codex.footprint == 4_000)
        #expect(video.footprint == 2_000)
        #expect(interface.footprint == 2_000)
        #expect(video.detail?.contains("Sun") == true)
        #expect(codex.activeReason == "Video dışa aktarımı sürüyor")
        #expect(codex.projectNames == ["Sun"])
        #expect(Set(groups.filter { $0.kind == .project }.map(\.name)) == ["Moon", "Star"])
        #expect(groups.compactMap(\.footprint).reduce(0, +) == 6_000)
    }

    @Test func systemSimInfrastructureAndUnlinkedDeveloperWorkStaySeparate() throws {
        let groups = group([
            process(31, "launchd", path: "/sbin/launchd"),
            process(32, "SimMetalHost", path: "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Resources/SimMetalHost"),
            process(33, "node", cwd: "/Users/alex", footprint: 512 * 1_024 * 1_024, cpu: nil),
            process(34, "node", cwd: "/Users/alex/.config/tool", footprint: 512 * 1_024 * 1_024),
            process(35, "misc", cwd: "/")
        ])
        let system = try #require(groups.first { $0.name == "Sistem servisleri" })
        let infrastructure = try #require(groups.first { $0.name == "Simülatör altyapısı" })
        let unknownNode = groups.filter { $0.kind == .work && $0.name == "Node.js" }
        #expect(system.members.map(\.name) == ["launchd"])
        #expect(infrastructure.members.map(\.name) == ["SimMetalHost"])
        #expect(unknownNode.count == 2)
        #expect(unknownNode.allSatisfy { $0.projectNames.isEmpty && $0.uncertainty != nil })
        #expect(unknownNode.first { $0.cpu == nil }?.coverage?.cpuMeasured == 0)
        #expect(groups.compactMap(\.footprint).reduce(0, +) == 1_073_744_824)
    }

    @Test func codexProjectProcessesDoNotHideInInterfaceMemory() throws {
        let groups = group([
            process(41, "ChatGPT", path: "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT"),
            process(42, "codex", parent: 41,
                    path: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"),
            process(43, "node", parent: 42, cwd: "/Volumes/SSD/Notebook"),
            process(44, "worker", parent: 43),
            process(45, "node", parent: 42, path: "/Applications/ChatGPT.app/Contents/Resources/cua_node/bin/node",
                    cwd: "/Volumes/SSD/Notebook"),
            process(46, "ffmpeg", parent: 42, arguments: ["-i", "(girdi)"])
        ])
        let codex = try #require(groups.first { $0.name == "Codex" })
        let project = try #require(codex.members.first { $0.name == "Notebook" })
        #expect(codex.projectNames == ["Notebook"])
        #expect(project.footprint == 2_000)
        #expect(project.children.map(\.name) == ["node", "worker"])
        #expect(project.coverage?.total == 2)
        #expect(codex.members.first { $0.name == "Arayüz ve yardımcılar" }?.footprint == 3_000)
        #expect(codex.uncertainty?.contains("FFmpeg") == true)
        #expect(codex.footprint == 6_000)
    }

    @Test func xcodeSchemeNamedTestIsNotAnActiveTest() throws {
        let groups = group(deviceProcesses + [
            process(14, "xcodebuild", arguments: ["-scheme", "Test", "build", "-destination", "id=\(firstID)"])
        ], devices: devices)
        let simulator = try #require(groups.first { $0.id.contains(firstID) })
        let build = try #require(groups.first { $0.name == "Xcode derlemesi" })
        #expect(simulator.activeReason == nil)
        #expect(simulator.uncertainty?.contains("derlemesi") == true)
        #expect(build.projectNames == ["Test"])
    }

    @Test func inspectingTestsIsNotAnActiveBuildOrTest() throws {
        let groups = group(deviceProcesses + [
            process(14, "xcodebuild", arguments: ["test", "-enumerate-tests", "-destination", "id=\(firstID)"])
        ], devices: devices)
        let simulator = try #require(groups.first { $0.id.contains(firstID) })
        #expect(simulator.activeReason == nil)
        #expect(simulator.uncertainty == nil)
        #expect(simulator.idleEligible)
        #expect(groups.allSatisfy { $0.activeReason == nil })
    }

    @Test func compilerArchitectureIsNotAProjectAndNodeScriptTakesPrecedenceOverCwd() throws {
        let compiler = process(75, "swiftc", arguments: ["-target", "arm64-apple-macos15.0", "-c"])
        let node = process(76, "node", cwd: "/Volumes/Test/First", executableScriptPath: "/Volumes/Test/Second/server.js")
        let groups = group([compiler, node], projectPaths: ["/Volumes/Test/First", "/Volumes/Test/Second"])
        let build = try #require(groups.first { $0.name == "Swift derlemesi" })
        #expect(build.projectNames.isEmpty)
        #expect(!build.evidence.contains { $0.contains("arm64-apple") })
        #expect(groups.filter { $0.kind == .project }.map(\.name) == ["Second"])
    }

    @Test func frontendBuildDevelopmentAndPreviewJobsRemainDistinct() throws {
        let next = "/Projects/Web/node_modules/next/dist/bin/next"
        let vite = "/Projects/Web/node_modules/vite/bin/vite.js"
        let rows = group([
            process(77, "node", arguments: [next, "build"], executableScriptPath: next),
            process(78, "node", cwd: "/Projects/Web", arguments: [vite, "dev"], executableScriptPath: vite),
            process(79, "node", arguments: [vite, "preview"], executableScriptPath: vite),
            process(80, "node", arguments: [next, "start"], executableScriptPath: next),
            process(88, "node", arguments: [vite, "dev"], executableScriptPath: "/Projects/Worker/worker.js")
        ])
        #expect(Set(rows.map(\.name)) == ["Derleme", "Geliştirme sunucusu", "Önizleme sunucusu", "Uygulama sunucusu", "Worker"])
        #expect(rows.first { $0.name == "Geliştirme sunucusu" }?.projectNames == ["Web"])
    }

    @Test func sharedBuildServiceKeepsCompilerSeparateAndWarnsAboutClosingXcode() throws {
        let xcode = process(81, "Xcode", path: "/Applications/Xcode.app/Contents/MacOS/Xcode")
        let service = process(82, "XCBBuildService", path: "/Applications/Xcode.app/Contents/XCBBuildService.bundle/Contents/MacOS/XCBBuildService")
        let compiler = process(83, "clang", parent: 82, arguments: ["-c"])
        let groups = group([xcode, service, compiler], quittableApplications: [81])
        let application = try #require(groups.first { $0.name == "Xcode" })
        let build = try #require(groups.first { $0.name == "Clang derlemesi" })
        #expect(application.uncertainty?.contains("Ortak Xcode derleme servisinde") == true)
        #expect(application.activityIdentity != nil)
        #expect(application.footprint == 2_000)
        #expect(build.footprint == 1_000)
    }

    @Test func embeddedCodexQuitNamesTheActualHostAndKeepsTheOperationScope() throws {
        let host = process(84, "ChatGPT", path: "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT")
        let codexPath = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
        let cli = process(85, "codex", parent: 84, path: codexPath)
        let oldBuild = process(86, "xcodebuild", parent: 85, arguments: ["build"])
        let newBuild = process(87, "xcodebuild", parent: 85, arguments: ["build"])
        let beforeGroups = group([host, cli, oldBuild], quittableApplications: [84])
        let afterGroups = group([host, cli, newBuild], quittableApplications: [84])
        let before = try #require(beforeGroups.first { $0.name == "Codex" })
        let after = try #require(afterGroups.first { $0.name == "Codex" })
        let request = try #require(AssessedGroup(group: before, recommendation: Recommendation(.keepOpen, "Xcode derlemesi sürüyor")).closeRequest)
        #expect(request.name == "ChatGPT")
        #expect(request.displayGroup == "Codex")
        #expect(request.caution?.contains("tüm pencerelerini") == true)
        #expect(request.caution?.contains("Xcode derlemesi") == true)
        #expect(before.activeReason == after.activeReason)
        #expect(before.activityIdentity != after.activityIdentity)
        #expect(before.memberIdentities?.count == 3)

        let translated = AppLanguage.$current.withValue(.english) {
            group([host, cli, oldBuild], quittableApplications: [84]).first { $0.id == before.id }
        }
        let english = try #require(translated)
        #expect(english.name == before.name)
        #expect(english.closeTarget == before.closeTarget)
        #expect(english.activeReason == "An Xcode build is in progress")
        #expect(english.members.contains { $0.name == "Interface and helpers" })
        let englishRequest = try #require(AssessedGroup(group: english, recommendation: Recommendation(.keepOpen, english.activeReason ?? "")).closeRequest)
        let updatedRequest = try #require(AssessedGroup(group: after, recommendation: Recommendation(.keepOpen, after.activeReason ?? "")).closeRequest)
        #expect(englishRequest.caution?.contains("all ChatGPT windows") == true)
        #expect(CloseBatch.validationFailure(for: englishRequest, current: [request]) == nil)
        #expect(CloseBatch.validationFailure(for: englishRequest, current: [updatedRequest]) == .activityChanged)
    }

    @Test func applicationCloseTargetsRequireVerifiedRunningAppRoot() throws {
        let editor = process(51, "Editor", path: "/Applications/Editor.app/Contents/MacOS/Editor")
        let unknown = RawProcess(pid: 52, name: "Viewer", executable: "/Applications/Viewer.app/Contents/MacOS/Viewer")
        let deviceHub = RawProcess(pid: 53, startedAt: clock, name: "DevicesTrampoline",
                                   executable: "/Applications/DeviceHub.app/Contents/MacOS/DevicesTrampoline",
                                   bundleIdentifier: "com.apple.dt.Devices")
        let monitor = RawProcess(pid: 54, startedAt: clock, name: "RAMBrief",
                                 executable: "/Applications/\(ProductIdentity.name).app/Contents/MacOS/RAMBrief",
                                 bundleIdentifier: ProductIdentity.bundleIdentifier)
        let helper = process(55, "node", parent: 51)
        let standalone = process(56, "node", footprint: 512 * 1_024 * 1_024)
        let system = process(57, "sysmond", path: "/usr/libexec/sysmond")
        let processes = [editor, unknown, deviceHub, monitor, helper, standalone, system]

        let allowed = group(processes, quittableApplications: [51, 52, 53, 54, 55, 56, 57])
        let startedAt = try #require(editor.startedAt)
        #expect(allowed.compactMap(\.closeTarget) == [.application(pid: 51, startedAt: startedAt)])
        let withoutOwner = group(processes, quittableApplications: [55])
        #expect(withoutOwner.allSatisfy { $0.closeTarget == nil })
    }

    @Test func simulatorCloseTargetUsesTheExactBootedDeviceAndLauncher() throws {
        let first = try #require(UUID(uuidString: firstID))
        let setPath = "/Volumes/Test/Simulator Devices"
        let listed = [
            RawSimulator(id: firstID, name: "Aynı iPhone", runtime: "iOS 27.2", deviceSetPath: setPath),
            RawSimulator(id: secondID, name: "Aynı iPhone", runtime: "iOS 27.2")
        ]

        let actual = group(deviceProcesses, devices: listed)
        #expect(actual.compactMap(\.closeTarget) == [
            .simulator(id: first, launcherPID: 10, startedAt: clock + 10, deviceSetPath: setPath)
        ])
        let individualOnly = group(deviceProcesses, devices: listed, inventoryAvailable: false)
        #expect(individualOnly.compactMap(\.closeTarget) == actual.compactMap(\.closeTarget))
        #expect(individualOnly.first { $0.id.contains(firstID) }?.uncertainty == nil)
        #expect(individualOnly.first { $0.id.contains(secondID) }?.uncertainty?.contains("Açık cihaz listesi") == true)

        let ambiguous = deviceProcesses + [process(59, "launchd_sim", simulatorID: firstID)]
        #expect(group(ambiguous, devices: listed).allSatisfy { $0.closeTarget == nil })
        let unverifiedLauncher = [process(10, "launchd_sim"), process(11, "SpringBoard", parent: 10, simulatorID: firstID)]
        #expect(group(unverifiedLauncher, devices: listed).allSatisfy { $0.closeTarget == nil })
    }

    @Test func codexPythonWorkerHasItsOwnTargetAndKeepsMCPAttribution() throws {
        let python = "/opt/homebrew/Python.framework/Versions/3.13/Resources/Python.app/Contents/MacOS/Python"
        let roots = [
            process(60, "ChatGPT", path: "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT"),
            process(61, "codex", parent: 60,
                    path: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex")
        ]
        let worker = process(62, "Python", parent: 61, path: python, footprint: 6_000, isMCPProcess: true,
                             mcpServiceName: "DaVinci Resolve MCP")
        let workerChild = process(63, "helper", parent: 62)
        let orphan = process(64, "Python", path: python, footprint: 5_000, isMCPProcess: true)
        let groups = group(roots + [worker, workerChild, orphan], quittableApplications: [60])

        let codex = try #require(groups.first { $0.name == "Codex" })
        let mcp = try #require(groups.first { $0.subtitle == "DaVinci Resolve MCP, PID 62" })
        let standalone = try #require(groups.first { $0.subtitle == "MCP arka plan süreci, PID 64" })
        #expect(codex.footprint == 3_000)
        #expect(mcp.kind == .work)
        #expect(mcp.footprint == 6_000)
        #expect(mcp.closeTarget == .process(pid: 62, startedAt: clock + 62, executable: python))
        #expect(mcp.closeCaution?.contains("Codex") == true)
        #expect(mcp.closeCaution?.contains("DaVinci Resolve") == true)
        #expect(mcp.evidence.contains("Süreç ağacı Codex ile eşleşiyor"))
        #expect(standalone.closeTarget == .process(pid: 64, startedAt: clock + 64, executable: python))
        #expect(standalone.evidence.contains("Uygulama bağlantısı doğrulanamadı"))
        #expect(groups.compactMap(\.footprint).reduce(0, +) == 14_000)
    }

    @Test func pythonProcessTargetRequiresExpectedUserIdentityAndHostScope() throws {
        let python = "/Applications/Python.app/Contents/MacOS/Python"
        let foreignUID: UInt32 = getuid() == 0 ? 1 : 0
        let regularApp = process(65, "Python", path: python)
        let foreign = process(66, "Python", path: python, uid: foreignUID)
        let noIdentity = RawProcess(pid: 67, uid: getuid(), name: "Python", executable: python, footprint: 1_000)
        let noPath = process(68, "Python")
        let simulator = process(69, "launchd_sim")
        let guest = process(70, "Python", parent: 69, path: python)
        let helperHost = process(71, "SimMetalHost", path: "/Library/Developer/CoreSimulator.framework/SimMetalHost")
        let simulatorHelperChild = process(72, "Python", parent: 71, path: python)
        let groups = group([regularApp, foreign, noIdentity, noPath, simulator, guest, helperHost, simulatorHelperChild],
                           quittableApplications: [65])
        #expect(groups.compactMap(\.closeTarget) == [.application(pid: 65, startedAt: clock + 65)])
        #expect(groups.first { $0.closeTarget != nil }?.footprint == 1_000)
        #expect(groups.compactMap(\.footprint).reduce(0, +) == 8_000)
    }

    private var devices: [RawSimulator] {
        [firstID, secondID].map { RawSimulator(id: $0, name: "iPhone 17 Pro Max", runtime: "iOS 27.2") }
    }

    private var deviceProcesses: [RawProcess] {
        [
            process(10, "launchd_sim", simulatorID: firstID),
            process(11, "SpringBoard", parent: 10, path: "/RuntimeRoot/SpringBoard"),
            process(12, "launchd_sim", simulatorID: secondID),
            process(13, "SpringBoard", parent: 12, path: "/RuntimeRoot/SpringBoard")
        ]
    }

    @Test func pythonDescendantChangesApprovalWithoutDoubleCounting() throws {
        let worker = process(81, "Python", path: "/usr/bin/python3")
        let shell = process(82, "sh", parent: 81)
        func request(_ pid: Int32?) throws -> CloseRequest {
            var processes = [worker, shell]
            if let pid {
                processes.append(process(pid, "ffmpeg", parent: 82, cwd: "/projects/Sun",
                                         arguments: ["-i", "(girdi)", "output.mp4"]))
            }
            let groups = group(processes, projectPaths: ["/projects/Sun"])
            #expect(groups.compactMap(\.footprint).reduce(0, +) == UInt64(processes.count * 1000))
            var engine = RecommendationEngine()
            let assessed = engine.assess(groups, pressure: .normal, date: clock + 800, uptime: 800)
            return try #require(assessed.first { $0.group.name == "Python" }?.closeRequest)
        }
        let before = try request(nil)
        let active = try request(83)
        let replacement = try request(84)
        #expect(active.action == .keepOpen)
        #expect(active.context?.contains("Sun") == true)
        #expect(active.caution?.contains("FFmpeg") == true)
        #expect(CloseBatch.validationFailure(for: before, current: [active]) == .activityChanged)
        #expect(CloseBatch.validationFailure(for: active, current: [replacement]) == .activityChanged)
    }

    private func process(
        _ pid: Int32, _ name: String, parent: Int32 = 1, path: String? = nil, cwd: String? = nil,
        arguments: [String] = [], simulatorID: String? = nil, footprint: UInt64? = 1_000, cpu: Double? = 0,
        uid: UInt32 = getuid(), isMCPProcess: Bool = false, mcpServiceName: String? = nil,
        executableScriptPath: String? = nil
    ) -> RawProcess {
        RawProcess(pid: pid, parentPID: parent, startedAt: clock + Double(pid), uid: uid, name: name,
                   executable: path, cwd: cwd, arguments: arguments, footprint: footprint, cpu: cpu,
                   simulatorID: simulatorID, isMCPProcess: isMCPProcess, mcpServiceName: mcpServiceName,
                   executableScriptPath: executableScriptPath)
    }

    private func group(
        _ processes: [RawProcess], devices: [RawSimulator] = [], inventoryAvailable: Bool = true,
        quittableApplications: Set<Int32> = [], projectPaths: [String] = []
    ) -> [GroupObservation] {
        let snapshot = RawSnapshot(date: clock + 800, uptime: 800, processes: processes, simulators: devices,
                                   simulatorInventoryAvailable: inventoryAvailable)
        return Grouping().groups(in: snapshot, projectPaths: projectPaths, quittableApplications: quittableApplications)
    }
}
