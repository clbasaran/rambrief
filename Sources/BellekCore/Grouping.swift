import Darwin
import Foundation

public struct Grouping: Sendable {
    public init() {}

    public func groups(
        in snapshot: RawSnapshot, projectPaths: [String], quittableApplications: Set<Int32> = []
    ) -> [GroupObservation] {
        let language = AppLanguage.current
        let graph = ProcessGraph(snapshot.processes, quittableApplications: quittableApplications)
        let watchedFolders = Set(projectPaths.map(standardPath))
            .sorted { ($0.count, $0) > ($1.count, $1) }
        var processesByDevice: [String: [ProcessItem]] = [:]
        var desktopProcesses: [ProcessItem] = []
        for item in graph.items {
            if let id = item.deviceID {
                processesByDevice[id, default: []].append(item)
            } else {
                desktopProcesses.append(item)
            }
        }

        var groups = simulatorGroups(
            in: snapshot,
            processesByDevice: processesByDevice,
            targets: XcodeTargets(desktopProcesses)
        )
        var apps: [Int32: [ProcessItem]] = [:]
        var detached: [String: [ProcessItem]] = [:]
        var system: [ProcessItem] = []
        var simulatorInfrastructure: [ProcessItem] = []
        var unlinked: [ProcessItem] = []

        // Carry risk through verified ancestry without charging the job twice.
        var pythonJobs: [Int32: [ProcessItem]] = [:]
        for job in desktopProcesses where job.job != nil {
            var parent = job.parentPID
            var visited: Set<Int32> = [job.process.pid]
            while let pid = parent, visited.insert(pid).inserted, let ancestor = graph.byPID[pid] {
                if ancestor.pythonWork != nil { pythonJobs[pid, default: []].append(job) }
                parent = ancestor.parentPID
            }
        }
        for item in desktopProcesses {
            if isSharedSimulatorProcess(item.process) {
                simulatorInfrastructure.append(item)
            } else if let python = item.pythonWork {
                groups.append(pythonGroup(item, work: python, watched: watchedFolders, jobs: pythonJobs[item.process.pid] ?? []))
            } else if let app = item.appRoot {
                apps[app, default: []].append(item)
            } else if item.job != nil {
                let root = graph.byPID[item.jobRoot ?? item.process.pid]?.process ?? item.process
                detached[processKey(root), default: []].append(item)
            } else if let root = item.jobRoot, let owner = graph.byPID[root] {
                detached[processKey(owner.process), default: []].append(item)
            } else if let project = projectHint(
                item.process, watched: watchedFolders, allowInference: isProjectTool(item.process)
            ),
                      let key = project.path {
                detached["project:\(key)", default: []].append(item)
            } else if isProjectTool(item.process),
                      (item.process.footprint ?? 0) >= 128 * 1_024 * 1_024 {
                groups.append(unlinkedDeveloperGroup(item))
            } else if isSystemProcess(item.process) {
                system.append(item)
            } else {
                unlinked.append(item)
            }
        }

        let sharedBuilds = desktopProcesses.compactMap { item -> String? in
            guard item.appRoot == nil, item.job == .build, item.usesSharedXcodeService,
                  let root = graph.byPID[item.jobRoot ?? item.process.pid] else { return nil }
            return jobIdentity(root)
        }
        for (pid, items) in apps {
            guard let owner = graph.byPID[pid] else { continue }
            groups.append(applicationGroup(
                owner: owner.process, items: items, watched: watchedFolders,
                hasQuitAction: quittableApplications.contains(pid), sharedBuilds: sharedBuilds
            ))
        }
        for (key, items) in detached {
            groups.append(detachedGroup(key: key, items: items, watched: watchedFolders))
        }
        if let group = supportingGroup(system, id: "system", name: language.text("Sistem servisleri", "System services"), icon: .system,
                                       evidence: language.text("Bu süreçler macOS tarafından yönetiliyor", "macOS manages these processes"),
                                       closeUnavailableReason: language.text("Sistem servisleri macOS tarafından yönetiliyor", "macOS manages system services")) {
            groups.append(group)
        }
        if let group = supportingGroup(simulatorInfrastructure, id: "simulator-infrastructure",
                                       name: language.text("Simülatör altyapısı", "Simulator infrastructure"), icon: .simulator,
                                       evidence: language.text("Ortak CoreSimulator süreçleri, tek bir cihazla eşleştirilemedi", "These CoreSimulator processes are shared across devices"),
                                       closeUnavailableReason: language.text("Kapatmak için cihazın kendi satırını seçin", "Select the individual device to shut it down")) {
            groups.append(group)
        }
        if let group = supportingGroup(unlinked, id: "unlinked", name: language.text("Bağımsız süreçler", "Standalone processes"), icon: .terminal,
                                       evidence: language.text("Bu süreçlerin uygulama veya proje bağlantısı doğrulanamadı", "Could not link these processes to an app or project"),
                                       closeUnavailableReason: language.text("Bu grupta seçilebilen tek bir süreç kimliği yok", "This group has no single process target to select"),
                                       kind: .work) {
            groups.append(group)
        }
        return groups.sorted { $0.id < $1.id }
    }

    private func simulatorGroups(
        in snapshot: RawSnapshot,
        processesByDevice: [String: [ProcessItem]],
        targets: XcodeTargets
    ) -> [GroupObservation] {
        let language = AppLanguage.current
        var listed: [String: RawSimulator] = [:]
        for simulator in snapshot.simulators { listed[simulator.id.uppercased()] = simulator }
        let deviceIDs = Set(listed.keys).union(processesByDevice.keys)
        let models = Dictionary(grouping: listed.values, by: SimulatorLabel.init)

        return deviceIDs.map { id in
            let device = listed[id]
            let items = processesByDevice[id] ?? []
            let launchers = items.filter { toolName($0.process) == "launchd_sim" }
            let launcher = launchers.count == 1 ? launchers.first?.process : nil
            let totals = Totals(items)
            let hasGuestTree = items.contains { toolName($0.process) == "springboard" }
            let runners = items.filter {
                $0.process.testDeviceID?.uppercased() == id || isSimulatorTestRunner($0.process)
            }.sorted { $0.process.pid < $1.process.pid }
            let guestApps = sortedProcesses(items).filter { isSimulatorGuestApplication($0.process) }
            let startedAt = launcher?.startedAt ?? device?.bootedAt
            let closeTarget = simulatorCloseTarget(device, launcher: launcher)
            var evidence = [language.text("Cihaz kimliği: \(id)", "Device ID: \(id)")]
            if launcher?.startedAt != nil {
                evidence.append(language.text("Açılış zamanı cihazın launchd_sim sürecinden ölçüldü", "The device’s launchd_sim process supplies the start time"))
            }
            if hasGuestTree {
                evidence.append(language.text("SpringBoard ve ilişkili süreçler cihaz kimliğiyle eşleşiyor", "SpringBoard and related processes match the device ID"))
            }

            let active: (key: String, text: String)?
            if let runner = runners.first {
                active = ("test-runner", language.text("Bu cihazla eşleşen bir test çalışıyor", "A test is running on this device"))
                evidence.append(language.text("\(runner.process.name) bu cihazın süreç ağacında", "\(runner.process.name) appears in this device’s process tree"))
            } else if targets.tests[id] != nil {
                active = ("xcode-test-target", language.text("Bu cihaz süren Xcode testinin hedefi", "An ongoing Xcode test targets this device"))
                evidence.append(language.text("Xcode testinin hedef kimliği bu cihazla eşleşiyor", "The Xcode test’s destination ID matches this device"))
            } else {
                active = nil
            }

            let uncertainty: (key: String, text: String)?
            if !targets.unresolved.isEmpty {
                uncertainty = ("xcode-unresolved", language.text("Xcode işi sürüyor, hedef cihaz doğrulanamadı", "Xcode work is running. Its destination could not be verified"))
            } else if targets.multiple[id] != nil {
                uncertainty = ("xcode-multiple", language.text("Xcode birden çok cihazı hedefliyor, bu cihazdaki etkin iş doğrulanamadı", "Xcode targets multiple devices. Activity on this device could not be verified"))
            } else if targets.builds[id] != nil {
                uncertainty = ("xcode-build", language.text("Xcode derlemesi bu cihazı hedefliyor, cihazdaki etkinlik doğrulanamadı", "An Xcode build targets this device. Activity on the device could not be verified"))
            } else if let guestApp = guestApps.first {
                uncertainty = ("guest-app:\(guestApp.process.name)", language.text("\(guestApp.process.name) cihazda çalışıyor, oturumun boşta olduğu doğrulanamadı", "\(guestApp.process.name) is running on the device. The session may be active"))
            } else if device == nil || (!snapshot.simulatorInventoryAvailable && closeTarget == nil) {
                uncertainty = ("inventory-unconfirmed", language.text("Açık cihaz listesi bu oturumu doğrulamadı", "The list of booted devices did not confirm this session"))
            } else if launcher == nil || !hasGuestTree || startedAt == nil {
                uncertainty = ("device-tree-unconfirmed", language.text("Cihazın açılışı veya süreç ağacı doğrulanamadı", "Could not verify the device’s start time or process tree"))
            } else if items.contains(where: { $0.process.executable == nil && toolName($0.process) != "launchd_sim" }) {
                uncertainty = ("guest-process-type-unavailable", language.text("Cihazdaki bazı süreçlerin türü okunamadı", "Could not identify some processes on this device"))
            } else {
                uncertainty = nil
            }
            if let uncertainty { evidence.append(uncertainty.text) }
            if !totals.allCPUAvailable && !items.isEmpty {
                evidence.append(language.text("Cihazdaki bazı süreçlerin CPU ölçümleri alınamadı", "CPU measurements are missing for some processes on this device"))
            }
            var context: [String] = []
            if let device {
                if !device.runtime.isEmpty { context.append(device.runtime) }
                if (models[SimulatorLabel(device)]?.count ?? 0) > 1 {
                    context.append(language.text("Kimlik \(id.prefix(8))", "ID \(id.prefix(8))"))
                }
            }
            let activity = runners.map { "runner:\(processKey($0.process))" } + guestApps.map { "guest:\(processKey($0.process))" }
                + targets.identities(for: id)
            let unavailable = closeTarget == nil
                ? (device?.deviceSetPath == nil
                    ? language.text("Bu cihazın açık oturumu veya cihaz kümesi doğrulanamadı", "Could not verify this device’s session or device set")
                    : language.text("Simülatörün doğrulanmış oturum bilgisi bekleniyor", "Waiting for a verified simulator session")) : nil
            let closeRisk = [active.map { "active:\($0.key)" }, uncertainty.map { "uncertain:\($0.key)" }]
                .compactMap { $0 }.joined(separator: "\n")

            return GroupObservation(
                id: "simulator:\(id)", kind: .simulator, name: device?.name ?? language.text("Simülatör \(id.prefix(8))", "Simulator \(id.prefix(8))"),
                subtitle: context.isEmpty ? nil : context.joined(separator: " · "),
                icon: .simulator, footprint: totals.footprint, inaccessibleCount: totals.inaccessibleCount,
                cpu: totals.allCPUAvailable ? totals.cpu : nil, members: sortedProcesses(items).map { member($0.process) },
                evidence: evidence, startedAt: startedAt,
                activeReason: active?.text, uncertainty: uncertainty?.text,
                idleEligible: uncertainty == nil && active == nil, coverage: totals.coverage,
                closeTarget: closeTarget, activityIdentity: combinedActivityIdentity(activity),
                closeUnavailableReason: unavailable, memberIdentities: totals.memberIdentities, closeRiskIdentity: closeRisk
            )
        }
    }

    private func supportingGroup(
        _ items: [ProcessItem], id: String, name: String, icon: GroupIcon, evidence: String,
        closeUnavailableReason: String, kind: GroupKind = .system
    ) -> GroupObservation? {
        guard !items.isEmpty else { return nil }
        let totals = Totals(items)
        return GroupObservation(
            id: id, kind: kind, name: name, icon: icon, footprint: totals.footprint,
            inaccessibleCount: totals.inaccessibleCount, cpu: totals.cpu,
            members: sortedProcesses(items).map { member($0.process) }, evidence: [evidence],
            uncertainty: kind == .work ? evidence : nil, coverage: totals.coverage,
            closeUnavailableReason: closeUnavailableReason, memberIdentities: totals.memberIdentities
        )
    }

    private func unlinkedDeveloperGroup(_ item: ProcessItem) -> GroupObservation {
        let language = AppLanguage.current
        let process = item.process
        let totals = Totals([item])
        let unknown = language.text("Bağlı uygulama ve proje doğrulanamadı", "Could not link this process to an app or project")
        return GroupObservation(
            id: "unlinked:\(processKey(process))", kind: .work, name: developerToolLabel(process),
            subtitle: "PID \(process.pid)", icon: .terminal,
            footprint: totals.footprint, inaccessibleCount: totals.inaccessibleCount, cpu: totals.cpu,
            members: [member(process)], evidence: [unknown], startedAt: process.startedAt,
            uncertainty: unknown, coverage: totals.coverage,
            closeUnavailableReason: language.text("Bu bağımsız süreç için kapatma desteği yok", "This standalone process cannot be closed here"),
            memberIdentities: totals.memberIdentities
        )
    }

    private func pythonGroup(_ item: ProcessItem, work: PythonWork, watched: [String], jobs: [ProcessItem]) -> GroupObservation {
        let language = AppLanguage.current
        let process = item.process
        let totals = Totals([item])
        let service = process.isMCPProcess ? process.mcpServiceName : nil
        let role: String
        let ownership: String
        let caution: String
        let cautionKey: String
        switch work.owner {
        case .codex:
            role = service ?? (process.isMCPProcess
                ? language.text("Codex MCP süreci", "Codex MCP process")
                : language.text("Codex arka plan süreci", "Codex background process"))
            ownership = language.text("Süreç ağacı Codex ile eşleşiyor", "The process tree links this process to Codex")
            if let service {
                caution = language.text("Bu süreç durursa Codex’in \(service) çağrıları kesilebilir", "Stopping this process may interrupt Codex calls to \(service)")
                cautionKey = "codex:service:\(service)"
            } else {
                caution = process.isMCPProcess
                    ? language.text("Bu süreç durursa bağlı Codex aracı ve yürüyen araç çağrısı kesilebilir", "Stopping this process may interrupt a connected Codex tool and any call in progress")
                    : language.text("Bu süreç durursa onu kullanan Codex işi kesilebilir", "Stopping this process may interrupt Codex work that depends on it")
                cautionKey = process.isMCPProcess ? "codex:mcp" : "codex:work"
            }
        case let .application(name):
            role = service ?? (process.isMCPProcess
                ? language.text("\(name) MCP süreci", "\(name) MCP process")
                : language.text("\(name) alt süreci", "\(name) child process"))
            ownership = language.text("Süreç ağacı \(name) ile eşleşiyor", "The process tree links this process to \(name)")
            caution = service.map { language.text("Bu süreç durursa \($0) çağrıları kesilebilir", "Stopping this process may interrupt calls to \($0)") }
                ?? language.text("Bu süreç durursa onu kullanan \(name) işi kesilebilir", "Stopping this process may interrupt \(name) work that depends on it")
            cautionKey = service.map { "service:\($0)" } ?? "app:\(name)"
        case .unknown:
            role = service ?? (process.isMCPProcess
                ? language.text("MCP arka plan süreci", "MCP background process")
                : language.text("Arka plan süreci", "Background process"))
            ownership = language.text("Uygulama bağlantısı doğrulanamadı", "Could not verify which app owns this process")
            caution = service.map { language.text("Bu süreç durursa \($0) çağrıları kesilebilir", "Stopping this process may interrupt calls to \($0)") }
                ?? (process.isMCPProcess
                    ? language.text("Bu süreç durursa ona bağlı MCP araç çağrıları kesilebilir", "Stopping this process may interrupt dependent MCP tool calls")
                    : language.text("Bu süreç durursa onu kullanan görev kesilebilir", "Stopping this process may interrupt work that depends on it"))
            cautionKey = service.map { "service:\($0)" } ?? (process.isMCPProcess ? "mcp" : "work")
        }

        var evidence = [ownership]
        if let service {
            evidence.append(language.text("Başlatma bilgisi \(service) ile eşleşiyor", "Launch metadata matches \(service)"))
        } else if process.isMCPProcess {
            evidence.append(language.text("Başlatma bilgisi bir MCP sürecini doğruluyor", "Launch metadata identifies an MCP process"))
        }
        let project = projectHint(process, watched: watched, allowInference: true)
        if let project { evidence.append(project.reason) }
        let linked = jobs.sorted { $0.process.pid < $1.process.pid }
        let projects = linked.compactMap { projectHint($0.process, watched: watched, allowInference: true)?.name }
        let names = Array(Set(linked.map { $0.job == .video ? "FFmpeg · " + jobTitle($0) : jobTitle($0) })).sorted().joined(separator: ", ")
        let note = linked.isEmpty ? nil : language.text("Alt iş: \(names)", "Child work: \(names)")
        if let note { evidence.append(note) }
        return GroupObservation(
            id: "python:\(processKey(process))", kind: .work, name: "Python",
            subtitle: "\(role), PID \(process.pid)", icon: .terminal,
            footprint: totals.footprint, inaccessibleCount: totals.inaccessibleCount, cpu: totals.cpu,
            members: [member(process)], evidence: evidence, startedAt: process.startedAt,
            activeReason: linked.contains { jobReason($0) != nil } ? note : nil,
            uncertainty: linked.allSatisfy { jobReason($0) == nil } ? note : nil,
            projectNames: Array(Set(projects + [project?.name].compactMap { $0 })).sorted(), coverage: totals.coverage,
            closeTarget: work.target, closeCaution: caution,
            activityIdentity: combinedActivityIdentity(linked.map { processKey($0.process) }),
            memberIdentities: totals.memberIdentities,
            closeRiskIdentity: "scope:python:\(cautionKey)"
        )
    }

    private func applicationGroup(
        owner: RawProcess, items: [ProcessItem], watched: [String], hasQuitAction: Bool, sharedBuilds: [String]
    ) -> GroupObservation {
        let language = AppLanguage.current
        let ownerBundle = outerBundle(owner.executable)
        let isEmbeddedCodex = ownerBundle?.lowercased().hasSuffix("/chatgpt.app") == true &&
            items.contains { item in
                guard let path = item.process.executable?.lowercased() else { return false }
                return path.contains("/codex framework.framework/") || path.contains("/resources/codex-cli/")
            }
        let isCodex = toolName(owner) == "codex" || isEmbeddedCodex
        let isSimulatorHost = isSharedSimulatorApplication(owner)
        let name = isCodex ? "Codex" : (owner.appName ?? owner.name)
        let totals = Totals(items)
        var jobs: [Int32: [ProcessItem]] = [:]
        var helpers: [ProcessItem] = []
        for item in items {
            if let root = item.jobRoot { jobs[root, default: []].append(item) }
            else { helpers.append(item) }
        }
        let jobsInOrder = jobs.compactMap { pid, jobItems -> (ProcessItem, [ProcessItem])? in
            guard let root = jobItems.first(where: { $0.process.pid == pid }) else { return nil }
            return (root, jobItems)
        }.sorted { ($0.0.job?.priority ?? 0, $0.0.process.pid) > ($1.0.job?.priority ?? 0, $1.0.process.pid) }
            .map { root, jobItems in (root, jobItems, bestProject(root, items: jobItems, watched: watched)) }
        let projects = isCodex ? codexProjects(in: helpers, watched: watched) : (remaining: helpers, groups: [])

        var members: [GroupMember] = []
        if isCodex && !projects.remaining.isEmpty {
            let metrics = Totals(projects.remaining)
            members.append(GroupMember(
                id: "\(processKey(owner)):ui", name: language.text("Arayüz ve yardımcılar", "Interface and helpers"),
                footprint: metrics.footprint, cpu: metrics.cpu,
                children: sortedProcesses(projects.remaining).map { member($0.process) }, coverage: metrics.coverage
            ))
        } else {
            members.append(contentsOf: sortedProcesses(projects.remaining).map { member($0.process) })
        }
        members.append(contentsOf: jobsInOrder.map { root, jobItems, project in
            jobMember(root: root, items: jobItems, isCodex: isCodex, project: project)
        })
        members.append(contentsOf: projects.groups.map { $0.member })

        var evidence: [String] = []
        if isCodex && (!jobsInOrder.isEmpty || !projects.groups.isEmpty) {
            evidence.append(language.text("İşler Codex’in süreç ağacıyla eşleşiyor", "The process tree links these jobs to Codex"))
            evidence.append(language.text("İşlerin bağlı olduğu Codex sohbeti doğrulanamadı", "Could not verify which Codex chat owns these jobs"))
        }
        if isSimulatorHost {
            evidence.append(language.text("Ortak Simülatör arayüzü ve yardımcıları", "Shared Simulator interface and helpers"))
        }
        let activeJobs = jobsInOrder.filter { $0.0.job?.activeReason != nil }
        let runningJob = activeJobs.first
        let hasUnclassifiedMedia = jobsInOrder.contains { $0.0.job == .media }
        let isXcode = owner.bundleIdentifier?.lowercased() == "com.apple.dt.xcode" || toolName(owner) == "xcode"
        let relevantSharedBuilds = isXcode ? sharedBuilds : []
        let sharedBuildWarning = relevantSharedBuilds.isEmpty ? nil
            : language.text("Ortak Xcode derleme servisinde iş sürüyor, bu uygulamayla bağlantısı doğrulanamadı", "The shared Xcode build service is busy. Its link to this app could not be verified")
        let uncertainty = sharedBuildWarning ?? (hasUnclassifiedMedia ? unverifiedMediaOutput : nil)
        let activityIdentity = combinedActivityIdentity(jobsInOrder.map { jobIdentity($0.0) } + relevantSharedBuilds)
        let closeRisk = [
            isEmbeddedCodex ? "scope:chatgpt-host" : nil,
            runningJob.map { "active:\($0.0.job?.rawValue ?? "work"):\(toolName($0.0.process))" },
            sharedBuildWarning != nil ? "uncertain:shared-xcode-build" : (hasUnclassifiedMedia ? "uncertain:ffmpeg-output" : nil)
        ].compactMap { $0 }.joined(separator: "\n")
        let projectHints = jobsInOrder.compactMap { $0.2 } + projects.groups.map(\.hint)
        evidence.append(contentsOf: uniqueStrings(projectHints.map(\.reason)))
        if let sharedBuildWarning { evidence.append(sharedBuildWarning) }
        let closeTarget: CloseTarget?
        let closeUnavailableReason: String?
        let isMonitor = owner.pid == ProcessInfo.processInfo.processIdentifier ||
            owner.bundleIdentifier == ProductIdentity.bundleIdentifier
        if hasQuitAction, !isSimulatorHost, let startedAt = owner.startedAt,
           owner.pid > 1, !isMonitor {
            closeTarget = .application(pid: owner.pid, startedAt: startedAt)
            closeUnavailableReason = nil
        } else {
            closeTarget = nil
            if isSimulatorHost {
                closeUnavailableReason = language.text("Kapatmak için cihazın kendi satırını seçin", "Select the individual device to shut it down")
            } else if isMonitor {
                closeUnavailableReason = language.text("\(ProductIdentity.name) kendi satırından kapatılamıyor", "Quit \(ProductIdentity.name) from its app menu")
            } else if owner.startedAt == nil {
                closeUnavailableReason = language.text("Uygulamanın süreç kimliği doğrulanamadı", "Could not verify the app’s process identity")
            } else {
                closeUnavailableReason = language.text("Bu uygulama normal macOS kapatma isteğine uygun görünmüyor", "A normal macOS quit request is unavailable for this app")
            }
        }

        return GroupObservation(
            id: "app:\(processKey(owner))",
            kind: .application, name: name, subtitle: isSimulatorHost ? language.text("Ortak uygulama", "Shared app") : nil,
            icon: .application(bundleIdentifier: owner.bundleIdentifier, executable: owner.executable),
            footprint: totals.footprint, inaccessibleCount: totals.inaccessibleCount, cpu: totals.cpu,
            members: members, evidence: evidence, startedAt: owner.startedAt,
            activeReason: runningJob.flatMap { jobReason($0.0) }, uncertainty: uncertainty,
            projectNames: uniqueStrings(projectHints.map(\.name)), coverage: totals.coverage, closeTarget: closeTarget,
            closeCaution: isEmbeddedCodex ? language.text("Kapatma isteği ChatGPT’nin tüm pencerelerini ve açık işlerini etkileyebilir", "Quitting may affect all ChatGPT windows and running tasks") : nil,
            closeDisplayName: isEmbeddedCodex ? "ChatGPT" : nil, activityIdentity: activityIdentity,
            closeUnavailableReason: closeUnavailableReason, memberIdentities: totals.memberIdentities, closeRiskIdentity: closeRisk
        )
    }

    private func detachedGroup(key: String, items: [ProcessItem], watched: [String]) -> GroupObservation {
        let language = AppLanguage.current
        let totals = Totals(items)
        let root = items.first { $0.jobRoot == $0.process.pid } ?? sortedProcesses(items)[0]
        let project = bestProject(root, items: items, watched: watched)
        let job = root.job
        let name = job.map { _ in jobTitle(root) } ?? project?.name ?? root.process.name
        var evidence = project.map { [$0.reason] } ?? []
        if toolName(root.process) == "xcodebuild" && root.process.testDeviceID == nil &&
            destinationIDs(root.process.arguments).isEmpty &&
            !hasExplicitNonSimulatorDestination(root.process.arguments) {
            evidence.append(language.text("Xcode işinin hedef cihazı doğrulanamadı", "Could not verify the Xcode job’s destination device"))
        }

        return GroupObservation(
            id: "work:\(key)", kind: job == nil ? .project : .work, name: name,
            icon: job?.icon ?? .code,
            footprint: totals.footprint, inaccessibleCount: totals.inaccessibleCount, cpu: totals.cpu,
            members: sortedProcesses(items).map { member($0.process) }, evidence: evidence,
            startedAt: job == nil ? nil : root.process.startedAt, activeReason: jobReason(root),
            uncertainty: job == .media ? unverifiedMediaOutput : nil,
            projectNames: job == nil ? [] : project.map { [$0.name] } ?? [], coverage: totals.coverage,
            closeUnavailableReason: language.text("Bu iş grubu doğrudan kapatılabilen bir uygulama veya Python süreci değil", "This group has no app or Python process eligible for a direct close request"),
            memberIdentities: totals.memberIdentities
        )
    }
}

private struct ProcessGraph {
    let items: [ProcessItem]
    let byPID: [Int32: ProcessItem]

    init(_ processes: [RawProcess], quittableApplications: Set<Int32>) {
        let raw = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        let ownUID = getuid()
        var pythonExecutables: [Int32: String] = [:]
        var appRoots: [String: [Int32]] = [:]
        var jobs: [Int32: Job] = [:]
        for process in raw.values {
            if let job = detectJob(process) { jobs[process.pid] = job }
            if let executable = process.executable, CloseTarget.isPythonExecutable(executable) {
                if !quittableApplications.contains(process.pid) {
                    pythonExecutables[process.pid] = executable
                    continue
                }
            }
            if let bundle = outerBundle(process.executable), isDirectAppExecutable(process.executable, in: bundle) {
                appRoots[bundle, default: []].append(process.pid)
            }
        }
        let appRootPIDs = Set(appRoots.values.joined())

        items = raw.values.map { process in
            var chain = [process]
            var visited = Set([process.pid])
            var child = process
            while let parent = raw[child.parentPID], !visited.contains(parent.pid),
                  let parentStart = parent.startedAt, let childStart = child.startedAt, parentStart <= childStart {
                chain.append(parent)
                visited.insert(parent.pid)
                child = parent
            }

            let deviceIDs = Set(chain.compactMap { $0.simulatorID?.uppercased() })
            let deviceID = deviceIDs.count == 1 ? deviceIDs.first : nil
            let app = chain.first { appRootPIDs.contains($0.pid) }
            let jobAncestors = chain.prefix { $0.pid != app?.pid }.compactMap { process in
                jobs[process.pid].map { (pid: process.pid, job: $0) }
            }
            let jobRoot = jobAncestors.first.flatMap { nearest in
                jobAncestors.prefix { $0.job.family == nearest.job.family }.last?.pid
            }
            var appPID = app?.pid
            if appPID == nil, jobRoot == nil, !chain.contains(where: { pythonExecutables[$0.pid] != nil }),
               let bundle = outerBundle(process.executable),
               let roots = appRoots[bundle], roots.count == 1 {
                appPID = roots.first
            }
            let pythonWork: PythonWork?
            if let executable = pythonExecutables[process.pid], let startedAt = process.startedAt,
               process.uid == ownUID, process.pid > 1, !chain.contains(where: isSimulatorProcess) {
                let ancestors = chain.dropFirst()
                let owner: PythonWork.Owner
                if ancestors.contains(where: isCodexProcess) {
                    owner = .codex
                } else if let owningApp = ancestors.first(where: { appRootPIDs.contains($0.pid) }) {
                    owner = .application(owningApp.appName ?? owningApp.name)
                } else {
                    owner = .unknown
                }
                pythonWork = PythonWork(
                    target: .process(pid: process.pid, startedAt: startedAt, executable: executable), owner: owner
                )
            } else {
                pythonWork = nil
            }
            return ProcessItem(process: process, parentPID: chain.dropFirst().first?.pid,
                               deviceID: deviceID, appRoot: appPID,
                               jobRoot: jobRoot, job: jobs[process.pid], pythonWork: pythonWork,
                               usesSharedXcodeService: jobs[process.pid] == .build && chain.contains(where: isSharedXcodeBuildService))
        }
        byPID = Dictionary(items.map { ($0.process.pid, $0) }, uniquingKeysWith: { first, _ in first })
    }
}

private struct ProcessItem {
    let process: RawProcess
    let parentPID: Int32?
    let deviceID: String?
    let appRoot: Int32?
    let jobRoot: Int32?
    let job: Job?
    let pythonWork: PythonWork?
    let usesSharedXcodeService: Bool
}

private struct PythonWork {
    enum Owner {
        case codex, application(String), unknown
    }

    let target: CloseTarget
    let owner: Owner
}

private struct SimulatorLabel: Hashable {
    let name: String
    let runtime: String

    init(_ simulator: RawSimulator) {
        name = simulator.name
        runtime = simulator.runtime
    }
}

private struct XcodeTargets {
    var tests: [String: Set<String>] = [:]
    var builds: [String: Set<String>] = [:]
    var multiple: [String: Set<String>] = [:]
    var unresolved: Set<String> = []

    init(_ desktopProcesses: [ProcessItem]) {
        for item in desktopProcesses {
            let process = item.process
            let confirmedTest = process.testDeviceID?.uppercased()
            guard toolName(process) == "xcodebuild", item.job != nil else {
                if let confirmedTest { tests[confirmedTest, default: []].insert("target-test:\(processKey(process))") }
                continue
            }
            let identity = jobIdentity(item)
            let destinations = flagValues("-destination", in: process.arguments)
            let ids = destinationIDs(process.arguments)
            if destinations.count > 1 {
                for id in ids { multiple[id, default: []].insert("target-selection:\(identity)") }
                if ids.count < destinations.count && !hasExplicitNonSimulatorDestination(process.arguments) {
                    unresolved.insert("target-unknown:\(identity)")
                }
            } else if let id = confirmedTest ?? ids.first {
                if confirmedTest != nil || item.job == .test {
                    tests[id, default: []].insert("target-test:\(identity)")
                } else {
                    builds[id, default: []].insert("target-build:\(identity)")
                }
            } else if !hasExplicitNonSimulatorDestination(process.arguments) {
                unresolved.insert("target-unknown:\(identity)")
            }
        }
    }

    func identities(for id: String) -> [String] {
        Array(unresolved) + Array(tests[id] ?? []) + Array(builds[id] ?? []) + Array(multiple[id] ?? [])
    }
}

private struct Totals {
    let footprint: UInt64?
    let inaccessibleCount: Int
    let cpu: Double?
    let allCPUAvailable: Bool
    let coverage: ProcessCoverage
    let memberIdentities: Set<ProcessIdentity>?

    init(_ items: [ProcessItem]) {
        let memory = items.compactMap { $0.process.footprint }
        let processors = items.compactMap { $0.process.cpu }
        footprint = memory.isEmpty ? nil : memory.reduce(0, +)
        inaccessibleCount = items.count - memory.count
        cpu = processors.isEmpty ? nil : processors.reduce(0, +)
        allCPUAvailable = !items.isEmpty && items.count == processors.count
        coverage = ProcessCoverage(total: items.count, ramMeasured: memory.count, cpuMeasured: processors.count)
        memberIdentities = !items.isEmpty && items.allSatisfy { $0.process.startedAt != nil }
            ? Set(items.map { $0.process.id }) : nil
    }
}

private enum Job: String {
    case test, build, video, media, development, server, preview

    enum Family { case compilation, media, development }

    var family: Family {
        switch self {
        case .test, .build: .compilation
        case .video, .media: .media
        case .development, .server, .preview: .development
        }
    }

    var title: String {
        let language = AppLanguage.current
        return switch self {
        case .test: "Test"
        case .build: language.text("Derleme", "Build")
        case .video: language.text("Video dışa aktarımı", "Video export")
        case .media: language.text("FFmpeg işlemi", "FFmpeg process")
        case .development: language.text("Geliştirme sunucusu", "Development server")
        case .server: language.text("Uygulama sunucusu", "Application server")
        case .preview: language.text("Önizleme sunucusu", "Preview server")
        }
    }

    var activeReason: String? {
        let language = AppLanguage.current
        return switch self {
        case .test: language.text("Test çalışıyor", "A test is running")
        case .build: language.text("Derleme sürüyor", "A build is in progress")
        case .video: language.text("Video dışa aktarımı sürüyor", "A video export is in progress")
        case .media: nil
        case .development: language.text("Geliştirme sunucusu çalışıyor", "A development server is running")
        case .server: language.text("Uygulama sunucusu çalışıyor", "An application server is running")
        case .preview: language.text("Önizleme sunucusu çalışıyor", "A preview server is running")
        }
    }

    var priority: Int {
        switch self {
        case .test: 5
        case .build: 4
        case .video: 3
        case .development, .server, .preview: 2
        case .media: 1
        }
    }

    var icon: GroupIcon {
        switch self {
        case .test, .build, .development, .server, .preview: .code
        case .video, .media: .video
        }
    }
}

private struct ProjectHint: Equatable {
    let name: String
    let path: String?
    let reason: String
    var fromCommand = false
}

private struct ProjectProcesses {
    let hint: ProjectHint
    let member: GroupMember
}

private func codexProjects(
    in helpers: [ProcessItem], watched: [String]
) -> (remaining: [ProcessItem], groups: [ProjectProcesses]) {
    let byPID = Dictionary(uniqueKeysWithValues: helpers.map { ($0.process.pid, $0) })
    var hints: [Int32: ProjectHint] = [:]
    for item in helpers where isProjectTool(item.process) && !isCodexSupportProcess(item.process) {
        if let hint = projectHint(item.process, watched: watched, allowInference: true), hint.path != nil {
            hints[item.process.pid] = hint
        }
    }
    guard !hints.isEmpty else { return (helpers, []) }

    var grouped: [String: (hint: ProjectHint, items: [ProcessItem])] = [:]
    var remaining: [ProcessItem] = []
    for item in helpers {
        guard !isCodexSupportProcess(item.process),
              let hint = projectAncestor(of: item, hints: hints, byPID: byPID), let path = hint.path else {
            remaining.append(item)
            continue
        }
        grouped[path, default: (hint, [])].items.append(item)
    }
    let groups = grouped.sorted { $0.key < $1.key }.map { path, group in
        let totals = Totals(group.items)
        return ProjectProcesses(hint: group.hint, member: GroupMember(
            id: "codex:project:\(path)", name: group.hint.name,
            detail: AppLanguage.current.text("Proje süreçleri · Sohbet doğrulanamadı", "Project processes, chat unverified"),
            footprint: totals.footprint,
            cpu: totals.cpu, children: sortedProcesses(group.items).map { member($0.process) }, coverage: totals.coverage
        ))
    }
    return (remaining, groups)
}

private func projectAncestor(
    of item: ProcessItem, hints: [Int32: ProjectHint], byPID: [Int32: ProcessItem]
) -> ProjectHint? {
    var candidate: ProcessItem? = item
    var visited = Set<Int32>()
    while let current = candidate, visited.insert(current.process.pid).inserted {
        if let hint = hints[current.process.pid] { return hint }
        candidate = current.parentPID.flatMap { byPID[$0] }
    }
    return nil
}

private func uniqueStrings(_ values: [String]) -> [String] {
    var seen: Set<String> = []
    return values.filter { seen.insert($0).inserted }
}

private func toolName(_ process: RawProcess) -> String {
    let name = process.executable.map(pathComponent) ?? process.name
    return name.lowercased()
}

private func developerToolLabel(_ process: RawProcess) -> String {
    let tool = toolName(process)
    return switch tool {
    case "node", "nodejs": "Node.js"
    case "bun": "Bun"
    case "deno": "Deno"
    case "ruby": "Ruby"
    case "go": "Go"
    default: tool.hasPrefix("python") ? "Python" : process.name
    }
}

private func isSharedSimulatorProcess(_ process: RawProcess) -> Bool {
    guard let executable = process.executable else { return false }
    return executable.contains("/CoreSimulator.framework/") || executable.contains("/CoreSimulatorUI.framework/")
}

private func isSharedXcodeBuildService(_ process: RawProcess) -> Bool {
    guard let path = process.executable else { return false }
    return ["XCBBuildService", "SWBBuildService"].contains { name in
        path.hasSuffix("/\(name).bundle/Contents/MacOS/\(name)") ||
            path.hasSuffix("/\(name).xpc/Contents/MacOS/\(name)")
    }
}

private func isSharedSimulatorApplication(_ process: RawProcess) -> Bool {
    let bundleIdentifier = process.bundleIdentifier?.lowercased()
    if bundleIdentifier == "com.apple.iphonesimulator" || bundleIdentifier == "com.apple.dt.devices" {
        return true
    }
    guard let executable = process.executable else { return false }
    return executable.hasSuffix(".app/Contents/Applications/DeviceHub.app/Contents/MacOS/DevicesTrampoline") ||
        executable.hasSuffix(".app/Contents/Developer/Applications/Simulator.app/Contents/MacOS/Simulator")
}

private func isSimulatorProcess(_ process: RawProcess) -> Bool {
    if process.simulatorID != nil || toolName(process) == "launchd_sim" ||
        isSharedSimulatorProcess(process) || isSharedSimulatorApplication(process) {
        return true
    }
    guard let path = process.executable else { return false }
    return path.contains("/RuntimeRoot/") || path.contains("/CoreSimulator/Devices/")
}

private func isCodexProcess(_ process: RawProcess) -> Bool {
    if process.bundleIdentifier?.lowercased() == "com.openai.codex" { return true }
    guard let path = process.executable?.lowercased() else { return false }
    return path.contains("/contents/resources/codex-cli/") || path.contains("/codex framework.framework/") ||
        path.hasSuffix("/codex.app/contents/macos/codex")
}

private func simulatorCloseTarget(_ device: RawSimulator?, launcher: RawProcess?) -> CloseTarget? {
    guard let device, let path = device.deviceSetPath, path.hasPrefix("/"),
          let id = UUID(uuidString: device.id), let launcher, launcher.pid > 1,
          launcher.simulatorID?.uppercased() == id.uuidString,
          let startedAt = launcher.startedAt, device.bootedAt == nil || device.bootedAt == startedAt else {
        return nil
    }
    return .simulator(id: id, launcherPID: launcher.pid, startedAt: startedAt, deviceSetPath: path)
}

private func isSystemProcess(_ process: RawProcess) -> Bool {
    if process.pid < 2 { return true }
    guard let executable = process.executable else { return false }
    let path = executable.hasPrefix("/System/Volumes/Data/")
        ? String(executable.dropFirst("/System/Volumes/Data".count)) : executable
    return ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/System/"].contains {
        path.hasPrefix($0)
    }
}

private func isCodexSupportProcess(_ process: RawProcess) -> Bool {
    guard let path = process.executable?.lowercased() else { return false }
    return ["/codex framework.framework/", "/chatgpt.app/contents/resources/", "/codex.app/contents/resources/",
            "/library/application support/codex/", "/.codex/"].contains { path.contains($0) }
}

private func jobTitle(_ item: ProcessItem) -> String {
    guard let job = item.job else { return item.process.name }
    let language = AppLanguage.current
    let tool = toolName(item.process)
    return switch (job, tool) {
    case (.test, "xcodebuild"), (.test, "xctest"): language.text("Xcode testi", "Xcode test")
    case (.test, "swift"), (.test, "swift-test"): language.text("Swift testi", "Swift test")
    case (.build, "xcodebuild"): language.text("Xcode derlemesi", "Xcode build")
    case (.build, "swift"), (.build, "swift-build"), (.build, "swift-frontend"), (.build, "swiftc"): language.text("Swift derlemesi", "Swift build")
    case (.build, "clang"), (.build, "clang++"): language.text("Clang derlemesi", "Clang build")
    default: job.title
    }
}

private func jobReason(_ item: ProcessItem) -> String? {
    guard let job = item.job else { return nil }
    let language = AppLanguage.current
    return switch (job, toolName(item.process)) {
    case (.test, "xcodebuild"), (.test, "xctest"): language.text("Xcode testi çalışıyor", "An Xcode test is running")
    case (.build, "xcodebuild"): language.text("Xcode derlemesi sürüyor", "An Xcode build is in progress")
    default: job.activeReason
    }
}

private var unverifiedMediaOutput: String {
    AppLanguage.current.text("FFmpeg çalışıyor, video çıktısı doğrulanamadı", "FFmpeg is running. Video output could not be verified")
}

private func outerBundle(_ executable: String?) -> String? {
    guard let executable, !executable.contains("/RuntimeRoot/"),
          !executable.contains("/Containers/Bundle/Application/"),
          let boundary = executable.range(of: ".app/Contents/") else { return nil }
    return String(executable[..<boundary.lowerBound]) + ".app"
}

private func isDirectAppExecutable(_ executable: String?, in bundle: String) -> Bool {
    guard let executable else { return false }
    let macOS = bundle + "/Contents/MacOS/"
    return executable.hasPrefix(macOS) && !executable.dropFirst(macOS.count).contains("/")
}

private func processKey(_ process: RawProcess) -> String {
    let start = process.startedAt.map { String($0.timeIntervalSince1970.bitPattern) } ?? "unknown"
    return "\(process.pid):\(start)"
}

private func jobIdentity(_ item: ProcessItem) -> String {
    "\(item.job?.rawValue ?? "work"):\(processKey(item.process))"
}

private func combinedActivityIdentity(_ identities: [String]) -> String? {
    guard !identities.isEmpty else { return nil }
    return Set(identities).sorted().joined(separator: ",")
}

private func isSimulatorTestRunner(_ process: RawProcess) -> Bool {
    let tool = toolName(process)
    let executable = process.executable?.lowercased()
    return tool == "xctest" || executable?.contains(".xctest/") == true ||
        (executable?.contains("/containers/bundle/application/") == true &&
         executable?.contains("-runner.app/") == true)
}

private func isSimulatorGuestApplication(_ process: RawProcess) -> Bool {
    guard let path = process.executable?.lowercased() else { return false }
    return path.contains("/containers/bundle/application/") ||
        (path.contains("/build/products/") && path.contains(".app/"))
}

private func detectJob(_ process: RawProcess) -> Job? {
    let tool = toolName(process)
    let args = process.arguments.map { $0.lowercased() }
    if args.contains(where: { ["--help", "-help", "-h", "--version", "-version"].contains($0) }) {
        return nil
    }

    switch tool {
    case "xcodebuild":
        if args.isEmpty || XcodeArguments.isInspection(in: process.arguments) { return nil }
        let actions = XcodeArguments.actions(in: process.arguments)
        if actions.contains("test") || actions.contains("test-without-building") { return .test }
        return .build
    case "xctest", "swift-test": return .test
    case "swift-build": return .build
    case "swift-frontend", "swiftc", "clang", "clang++", "ld", "metal", "actool", "ibtool":
        return args.contains(where: { ["-frontend", "-c", "-o", "--compile"].contains($0) }) ? .build : nil
    case "swift":
        if args.contains("test") { return .test }
        return args.contains("build") ? .build : nil
    case "ffmpeg":
        let videoExtensions = ["mov", "mp4", "m4v", "mkv", "mxf", "webm", "avi", "mpg", "mpeg", "gif"]
        let output = args.enumerated().contains { index, arg in
            guard !arg.hasPrefix("-"), index == 0 || args[index - 1] != "-i" else { return false }
            return videoExtensions.contains((arg as NSString).pathExtension)
        }
        return output ? .video : .media
    case "node", "nodejs", "bun", "npm", "pnpm", "yarn", "deno", "vite", "next", "webpack-dev-server":
        if let frontend = frontendJob(tool: tool, arguments: args, executableScript: process.executableScriptPath?.lowercased()) {
            return frontend
        }
        if ["npm", "pnpm", "yarn", "bun"].contains(tool), args.starts(with: ["run", "dev"]) {
            return .development
        }
        return nil
    default: return nil
    }
}

private func frontendJob(tool: String, arguments: [String], executableScript: String?) -> Job? {
    if let executableScript, frontendScript(executableScript) == nil { return nil }
    if let first = arguments.first, first == "next-server" || first.hasPrefix("next-server (") {
        return .server
    }
    let recognized: Set<String> = ["vite", "next", "webpack-dev-server", "react-scripts"]
    let framework: String
    let command: String?
    if recognized.contains(tool) {
        framework = tool
        command = arguments.first
    } else if let index = arguments.firstIndex(where: { frontendScript($0) != nil }),
              let script = frontendScript(arguments[index]) {
        framework = script
        command = arguments.dropFirst(index + 1).first
        if arguments[index].hasSuffix("/react-scripts/scripts/start.js") { return .development }
        if arguments[index].hasSuffix("/react-scripts/scripts/build.js") { return .build }
        if arguments[index].hasSuffix("/react-scripts/scripts/test.js") { return .test }
    } else {
        return nil
    }

    switch (framework, command) {
    case ("next", "build"), ("vite", "build"), ("react-scripts", "build"): return .build
    case ("vite", "preview"): return .preview
    case ("next", "start"): return .server
    case ("react-scripts", "test"): return .test
    case ("next", "dev"), ("vite", "dev"), ("vite", "serve"), ("vite", nil),
         ("webpack-dev-server", nil), ("webpack-dev-server", "serve"), ("react-scripts", "start"):
        return .development
    default: return nil
    }
}

private func frontendScript(_ argument: String) -> String? {
    if argument.hasSuffix("/vite/bin/vite.js") || argument.hasSuffix("/.bin/vite") { return "vite" }
    if argument.hasSuffix("/next/dist/bin/next") || argument.hasSuffix("/.bin/next") { return "next" }
    if argument.hasSuffix("/webpack-dev-server/bin/webpack-dev-server.js") || argument.hasSuffix("/.bin/webpack-dev-server") {
        return "webpack-dev-server"
    }
    if argument.contains("/react-scripts/scripts/") || argument.hasSuffix("/react-scripts/bin/react-scripts.js") ||
        argument.hasSuffix("/.bin/react-scripts") { return "react-scripts" }
    return nil
}

private func destinationIDs(_ args: [String]) -> [String] {
    flagValues("-destination", in: args).compactMap { destination in
        for component in destination.split(separator: ",") {
            let fields = component.split(separator: "=", maxSplits: 1)
            if fields.count == 2, fields[0].trimmingCharacters(in: .whitespaces).lowercased() == "id",
               let uuid = UUID(uuidString: fields[1].trimmingCharacters(in: .whitespaces)) {
                return uuid.uuidString
            }
        }
        return nil
    }
}

private func hasExplicitNonSimulatorDestination(_ args: [String]) -> Bool {
    let values = flagValues("-destination", in: args)
    if !values.isEmpty {
        return values.allSatisfy { value in
            let lower = value.lowercased()
            return lower.contains("platform=") && !lower.contains("simulator")
        }
    }
    let sdks = flagValues("-sdk", in: args).map { $0.lowercased() }
    return !sdks.isEmpty && sdks.allSatisfy {
        $0.hasPrefix("macosx") || $0.hasPrefix("iphoneos") || $0.hasPrefix("watchos") ||
            $0.hasPrefix("appletvos") || $0.hasPrefix("xros")
    }
}

private func flagValues(_ flag: String, in args: [String]) -> [String] {
    args.indices.compactMap { index in
        let entry = args[index]
        let lower = entry.lowercased()
        if lower == flag && index + 1 < args.count { return args[index + 1] }
        if lower.hasPrefix(flag + "=") { return String(entry.dropFirst(flag.count + 1)) }
        return nil
    }
}

private func projectHint(_ process: RawProcess, watched: [String], allowInference: Bool) -> ProjectHint? {
    let language = AppLanguage.current
    let cwd = process.cwd.map(standardPath)
    let tool = toolName(process)
    func absolutePath(_ path: String) -> String? {
        if path.hasPrefix("/") { return standardPath(path) }
        guard let cwd else { return nil }
        return standardPath(cwd + "/" + path)
    }
    if tool == "xcodebuild" {
        let explicitProjects = ["-workspace", "-project"].flatMap { flagValues($0, in: process.arguments) }
        let fileArgs = process.arguments.filter {
            let name = $0.lowercased()
            return name.hasSuffix(".xcodeproj") || name.hasSuffix(".xcworkspace")
        }
        if let path = (explicitProjects + fileArgs).lazy.compactMap(absolutePath).first {
            if let folder = watched.first(where: { isInside(path, folder: $0) }) { return watchedHint(folder, fromCommand: true) }
            let name = (pathComponent(path) as NSString).deletingPathExtension
            return ProjectHint(name: name, path: path,
                               reason: language.text("Xcode proje veya çalışma alanı adı: \(name)", "Xcode project or workspace “\(name)”"),
                               fromCommand: true)
        }
    }
    if ["swift", "swift-build", "swift-test", "swift-package"].contains(tool),
       let path = flagValues("--package-path", in: process.arguments).lazy.compactMap(absolutePath).first {
        if let folder = watched.first(where: { isInside(path, folder: $0) }) { return watchedHint(folder, fromCommand: true) }
        if canNameProject(from: path) {
            let name = pathComponent(path)
            return ProjectHint(name: name, path: path,
                               reason: language.text("Swift paket klasörü: \(name)", "Swift package folder “\(name)”"), fromCommand: true)
        }
    }
    if let script = process.executableScriptPath.flatMap(absolutePath), frontendScript(script.lowercased()) == nil {
        if let folder = watched.first(where: { isInside(script, folder: $0) }) { return watchedHint(folder, fromCommand: true) }
        let folder = (script as NSString).deletingLastPathComponent
        guard canNameProject(from: folder) else { return nil }
        let name = pathComponent(folder)
        return ProjectHint(name: name, path: folder,
                           reason: language.text("Çalıştırılan betiğin klasörü: \(name)", "Script folder “\(name)”"), fromCommand: true)
    }
    if let cwd, let folder = watched.first(where: { isInside(cwd, folder: $0) }) { return watchedHint(folder) }
    guard allowInference else { return nil }
    if tool == "xcodebuild", let target = (flagValues("-target", in: process.arguments) + flagValues("-scheme", in: process.arguments)).first,
       !target.contains("/"), !target.isEmpty {
        return ProjectHint(name: target, path: nil,
                           reason: language.text("Xcode şeması veya hedefi: \(target)", "Xcode scheme or target “\(target)”"))
    }
    if let cwd, canNameProject(from: cwd) {
        let name = pathComponent(cwd)
        return ProjectHint(name: name, path: cwd, reason: language.text("Çalışma klasörü: \(name)", "Working folder “\(name)”"))
    }
    return nil
}

private func bestProject(_ root: ProcessItem, items: [ProcessItem], watched: [String]) -> ProjectHint? {
    let ownHint = projectHint(root.process, watched: watched, allowInference: false)
    if let ownHint, ownHint.fromCommand { return ownHint }
    let childHints = items.filter { $0.process.pid != root.process.pid }
        .compactMap { projectHint($0.process, watched: watched, allowInference: false) }
    let explicitChildren = childHints.filter(\.fromCommand)
    if let hint = explicitChildren.first {
        return explicitChildren.allSatisfy { $0.path == hint.path } ? hint : nil
    }
    if let ownHint { return ownHint }
    if let hint = childHints.first, childHints.allSatisfy({ $0.path == hint.path }) { return hint }
    return projectHint(root.process, watched: watched, allowInference: root.job != nil || isProjectTool(root.process))
}

private func watchedHint(_ folder: String, fromCommand: Bool = false) -> ProjectHint {
    let name = pathComponent(folder)
    let language = AppLanguage.current
    let reason = fromCommand
        ? language.text("Komutun kullandığı yol izlenen \(name) klasörüyle eşleşiyor", "The command points to the watched folder “\(name)”")
        : language.text("Çalışma klasörü izlenen \(name) klasörüyle eşleşiyor", "The working folder matches the watched folder “\(name)”")
    return ProjectHint(name: name, path: folder, reason: reason, fromCommand: fromCommand)
}

private func isProjectTool(_ process: RawProcess) -> Bool {
    let tools: Set<String> = ["node", "nodejs", "deno", "bun", "npm", "pnpm", "yarn", "ruby", "go"]
    let name = toolName(process)
    return tools.contains(name) || name.hasPrefix("python")
}

private func standardPath(_ path: String) -> String {
    var normalized = (path as NSString).standardizingPath
    if normalized.hasPrefix("/System/Volumes/Data/") {
        normalized = String(normalized.dropFirst("/System/Volumes/Data".count))
    }
    if ["/var/", "/tmp/", "/etc/"].contains(where: { normalized.hasPrefix($0) }) {
        normalized = "/private" + normalized
    }
    return normalized
}

private func isInside(_ path: String, folder: String) -> Bool {
    path == folder || path.hasPrefix(folder == "/" ? folder : folder + "/")
}

private func pathComponent(_ path: String) -> String {
    (path as NSString).lastPathComponent
}

private func canNameProject(from folder: String) -> Bool {
    let components = folder.lowercased().split(separator: "/")
    let generalFolders: Set<Substring> = ["desktop", "documents", "downloads", "developer", "projects",
                                           "bin", "build", "dist", "scripts", "src", "tmp"]
    let serviceFolders: Set<Substring> = [
        ".agents", ".cache", ".codex", ".config", ".fnm", ".local", ".nvm", "cache", "caches",
        "deriveddata", "library", "node_modules"
    ]
    guard let name = components.last, !generalFolders.contains(name),
          !components.contains(where: { serviceFolders.contains($0) }) else { return false }
    let excludedRoots = ["/system", "/private", "/applications", "/usr", "/bin", "/opt", "/cores", "/dev"]
    guard !excludedRoots.contains(where: { isInside(folder.lowercased(), folder: $0) }) else { return false }
    return components.count >= 2 &&
        ((components.first != "users" && components.first != "volumes") || components.count >= 3)
}

private func sortedProcesses(_ items: [ProcessItem]) -> [ProcessItem] {
    items.sorted {
        if $0.process.footprint != $1.process.footprint {
            return ($0.process.footprint ?? 0) > ($1.process.footprint ?? 0)
        }
        return $0.process.pid < $1.process.pid
    }
}

private func member(_ process: RawProcess) -> GroupMember {
    GroupMember(id: processKey(process), name: process.appName ?? process.name,
                pid: process.pid, detail: "PID \(process.pid)", footprint: process.footprint, cpu: process.cpu,
                coverage: ProcessCoverage(total: 1, ramMeasured: process.footprint == nil ? 0 : 1,
                                          cpuMeasured: process.cpu == nil ? 0 : 1))
}

private func jobMember(root: ProcessItem, items: [ProcessItem], isCodex: Bool, project: ProjectHint?) -> GroupMember {
    let totals = Totals(items)
    let details = [project?.name, isCodex ? AppLanguage.current.text("Sohbet doğrulanamadı", "Chat unverified") : nil].compactMap { $0 }
    return GroupMember(id: "job:\(processKey(root.process))", name: jobTitle(root),
                       detail: details.isEmpty ? nil : details.joined(separator: " · "),
                       footprint: totals.footprint, cpu: totals.cpu,
                       children: sortedProcesses(items).map { member($0.process) }, coverage: totals.coverage)
}
