import Darwin
import Foundation
import Security

public enum MemoryPressure: Int, CaseIterable, Sendable {
    case normal = 1
    case warning = 2
    case critical = 4
}

public struct SystemMemoryDetails: Sendable {
    public let usedEstimate: UInt64
    public let wiredBytes: UInt64
    public let fileBackedBytes: UInt64
    public let swapInBytes: UInt64
    public let swapOutBytes: UInt64

    public init(usedEstimate: UInt64, wiredBytes: UInt64, fileBackedBytes: UInt64, swapInBytes: UInt64, swapOutBytes: UInt64) {
        self.usedEstimate = usedEstimate
        self.wiredBytes = wiredBytes
        self.fileBackedBytes = fileBackedBytes
        self.swapInBytes = swapInBytes
        self.swapOutBytes = swapOutBytes
    }
}

public enum ProcessListStatus: Equatable, Sendable {
    case complete, partial, unavailable
}

public struct ProcessListReading: Sendable {
    public let status: ProcessListStatus
    public let coverage: ProcessCoverage
    public let groupsSampledAt: Date?

    public init(status: ProcessListStatus, coverage: ProcessCoverage, groupsSampledAt: Date?) {
        self.status = status
        self.coverage = coverage
        self.groupsSampledAt = groupsSampledAt
    }

    public static let unavailable = ProcessListReading(
        status: .unavailable, coverage: ProcessCoverage(total: 0, ramMeasured: 0, cpuMeasured: 0), groupsSampledAt: nil
    )
}

public enum SimulatorInventoryStatus: Equatable, Sendable {
    case current, refreshing, stale, unavailable
}

public struct RawProcess: Sendable {
    public let pid: Int32
    public let parentPID: Int32
    public let startedAt: Date?
    public let uid: UInt32?
    public let name: String
    public let executable: String?
    public let cwd: String?
    public let arguments: [String]
    public let footprint: UInt64?
    public let cpu: Double?
    public let simulatorID: String?
    public let testDeviceID: String?
    public let appName: String?
    public let bundleIdentifier: String?
    public let isMCPProcess: Bool
    public let mcpServiceName: String?
    public let executableScriptPath: String?

    public var id: ProcessIdentity { ProcessIdentity(pid: pid, startedAt: startedAt) }

    public init(
        pid: Int32, parentPID: Int32 = 1, startedAt: Date? = nil, uid: UInt32? = nil,
        name: String, executable: String? = nil, cwd: String? = nil, arguments: [String] = [],
        footprint: UInt64? = nil, cpu: Double? = nil, simulatorID: String? = nil,
        testDeviceID: String? = nil, appName: String? = nil, bundleIdentifier: String? = nil,
        isMCPProcess: Bool = false, mcpServiceName: String? = nil, executableScriptPath: String? = nil
    ) {
        self.pid = pid
        self.parentPID = parentPID
        self.startedAt = startedAt
        self.uid = uid
        self.name = name
        self.executable = executable
        self.cwd = cwd
        self.arguments = arguments
        self.footprint = footprint
        self.cpu = cpu
        self.simulatorID = simulatorID
        self.testDeviceID = testDeviceID
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.isMCPProcess = isMCPProcess
        self.mcpServiceName = mcpServiceName
        self.executableScriptPath = executableScriptPath
    }
}

public struct RawSimulator: Sendable {
    public let id: String
    public let name: String
    public let runtime: String
    public let bootedAt: Date?
    public let deviceSetPath: String?

    public init(id: String, name: String, runtime: String, bootedAt: Date? = nil, deviceSetPath: String? = nil) {
        self.id = id
        self.name = name
        self.runtime = runtime
        self.bootedAt = bootedAt
        self.deviceSetPath = deviceSetPath
    }
}

public struct RawSnapshot: Sendable {
    public let date: Date
    public let uptime: TimeInterval
    public let pressure: MemoryPressure?
    public let physicalMemory: UInt64
    public let compressedMemory: UInt64?
    public let swapUsed: UInt64?
    public let memoryDetails: SystemMemoryDetails?
    public let systemCPU: Double?
    public let processes: [RawProcess]
    public let processListStatus: ProcessListStatus
    public let simulators: [RawSimulator]
    public let simulatorInventoryAvailable: Bool
    public let simulatorInventoryStatus: SimulatorInventoryStatus
    public let suspendedSincePreviousSample: Bool

    public init(
        date: Date, uptime: TimeInterval, pressure: MemoryPressure? = nil,
        physicalMemory: UInt64 = 0, compressedMemory: UInt64? = nil, swapUsed: UInt64? = nil,
        memoryDetails: SystemMemoryDetails? = nil, systemCPU: Double? = nil,
        processes: [RawProcess] = [], simulators: [RawSimulator] = [], simulatorInventoryAvailable: Bool = true,
        suspendedSincePreviousSample: Bool = false, processListStatus: ProcessListStatus = .complete,
        simulatorInventoryStatus: SimulatorInventoryStatus? = nil
    ) {
        self.date = date
        self.uptime = uptime
        self.pressure = pressure
        self.physicalMemory = physicalMemory
        self.compressedMemory = compressedMemory
        self.swapUsed = swapUsed
        self.memoryDetails = memoryDetails
        self.systemCPU = systemCPU
        self.processes = processes
        self.processListStatus = processListStatus
        self.simulators = simulators
        self.simulatorInventoryAvailable = simulatorInventoryAvailable
        self.simulatorInventoryStatus = simulatorInventoryStatus ?? (simulatorInventoryAvailable ? .current : .unavailable)
        self.suspendedSincePreviousSample = suspendedSincePreviousSample
    }
}

public actor SystemSampler {
    public enum CloseIdentity: Sendable {
        case matches, ended, changed, unavailable
    }

    private struct Metadata {
        var name: String
        var executable: String?
        var cwd: String?
        var arguments: [String] = []
        var simulatorID: String?
        var testDeviceID: String?
        var appName: String?
        var bundleIdentifier: String?
        var isMCPProcess = false
        var mcpServiceName: String?
        var executableScriptPath: String?
        var deviceFolder: URL?
        var checkedAt: TimeInterval
    }

    private var metadata = [ProcessIdentity: Metadata]()
    private var previousCPU = [ProcessIdentity: UInt64]()
    private var previousHostCPU: host_cpu_load_info_data_t?
    private var previousClock: (continuous: TimeInterval, awake: TimeInterval)?
    private var inventory: [RawSimulator]?
    private var lastSuccessfulInventory: TimeInterval?
    private var inventoryAttemptFailed = false
    private var lastInventoryAttempt: TimeInterval?
    private var inventoryProbe: Task<Void, Never>?
    private var simulatorRoots = Set<ProcessIdentity>()
    private var simulatorRootDevices = [ProcessIdentity: String]()
    private var localDevices = [ProcessIdentity: RawSimulator]()
    private let ticksToSeconds: Double
    private let kernelPageSize: UInt64
    private let physicalMemory = ProcessInfo.processInfo.physicalMemory
    private let ownUID = getuid()

    public init() {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        ticksToSeconds = Double(timebase.numer) / Double(max(1, timebase.denom)) / 1_000_000_000

        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var size: vm_size_t = 0
        if host_page_size(host, &size) == KERN_SUCCESS && size > 0 {
            kernelPageSize = UInt64(size)
        } else {
            kernelPageSize = UInt64(getpagesize())
        }
    }

    public func reset() {
        previousCPU.removeAll(keepingCapacity: true)
        previousHostCPU = nil
        previousClock = nil
    }

    public func sample(forClose: Bool = false) -> RawSnapshot {
        let now = Date()
        let uptime = Double(mach_continuous_time()) * ticksToSeconds
        let awake = Double(mach_absolute_time()) * ticksToSeconds
        let elapsed = previousClock.map { uptime - $0.continuous }
        let suspended = previousClock.map { uptime - $0.continuous - (awake - $0.awake) > 0.05 } ?? false
        let seconds = elapsed.flatMap { !suspended && (0.1...RecommendationEngine.maximumSampleGap).contains($0) ? $0 : nil }
        let pressure = Self.pressure()
        let swapUsed = Self.swapUsed()
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let memory = readMemory(host: host)
        let currentHostCPU = Self.hostCPU(host)
        let systemCPU: Double?
        if seconds != nil, let previousHostCPU, let currentHostCPU {
            systemCPU = Self.cpuPercentage(from: previousHostCPU, to: currentHostCPU)
        } else {
            systemCPU = nil
        }
        previousHostCPU = currentHostCPU
        let (pids, processListStatus) = Self.processIDs()
        var processes = [RawProcess]()
        processes.reserveCapacity(pids.count)
        var currentCPU = [ProcessIdentity: UInt64]()
        var currentIDs = Set<ProcessIdentity>()
        var currentSimulatorRoots = Set<ProcessIdentity>()
        var currentSimulatorDevices = [ProcessIdentity: String]()
        var inaccessiblePIDs = Set<Int32>()

        for pid in pids {
            var bsd = proc_bsdinfo()
            let read = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, Int32(MemoryLayout.size(ofValue: bsd)))
            let hasBSD = read == MemoryLayout.size(ofValue: bsd)
            var basename = Self.string(from: &bsd.pbi_name) ?? Self.string(from: &bsd.pbi_comm)
            if basename == nil { basename = Self.processName(pid) }
            guard let basename else {
                inaccessiblePIDs.insert(pid)
                continue
            }

            let startedAt = hasBSD ? Self.processStartDate(bsd) : nil
            let identity = ProcessIdentity(pid: pid, startedAt: startedAt)
            let uid = hasBSD ? bsd.pbi_uid : nil
            currentIDs.insert(identity)

            let details: Metadata
            if !forClose, let saved = metadata[identity], saved.name == basename, uptime - saved.checkedAt < 25 {
                details = saved
            } else {
                details = Self.inspect(pid: pid, name: basename, owned: uid == ownUID, uptime: uptime)
                if startedAt != nil { metadata[identity] = details }
            }

            var usage = rusage_info_v0()
            let measured = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V0, $0) == 0
                }
            }
            var cpu: Double?
            if measured && startedAt != nil {
                // proc_pid_rusage reports self user and system CPU time in nanoseconds.
                let total = usage.ri_user_time + usage.ri_system_time
                currentCPU[identity] = total
                if let previous = previousCPU[identity], let seconds, total >= previous {
                    cpu = Double(total - previous) / 1_000_000_000 / seconds * 100
                }
            }

            if basename == "launchd_sim" {
                currentSimulatorRoots.insert(identity)
                currentSimulatorDevices[identity] = details.simulatorID
            }
            processes.append(RawProcess(
                pid: pid, parentPID: hasBSD ? Int32(bsd.pbi_ppid) : 0,
                startedAt: startedAt, uid: uid, name: details.executable.map(Self.basename) ?? basename,
                executable: details.executable, cwd: details.cwd, arguments: details.arguments,
                footprint: measured ? usage.ri_phys_footprint : nil, cpu: cpu,
                simulatorID: details.simulatorID, testDeviceID: details.testDeviceID,
                appName: details.appName, bundleIdentifier: details.bundleIdentifier, isMCPProcess: details.isMCPProcess,
                mcpServiceName: details.mcpServiceName, executableScriptPath: details.executableScriptPath
            ))
        }

        if !inaccessiblePIDs.isEmpty {
            let fallback = Self.unmeasuredProcesses(pids: inaccessiblePIDs)
            processes.append(contentsOf: fallback)
            currentSimulatorRoots.formUnion(fallback.lazy.filter { $0.name == "launchd_sim" }.map(\.id))
        }

        metadata = metadata.filter { currentIDs.contains($0.key) }
        previousCPU = currentCPU
        previousClock = (uptime, awake)

        if processListStatus == .complete {
            let rootsChanged = simulatorRoots != currentSimulatorRoots
            simulatorRoots = currentSimulatorRoots
            if forClose || rootsChanged {
                let endedDevices = Set(simulatorRootDevices.filter { !currentSimulatorRoots.contains($0.key) }.map(\.value))
                inventory?.removeAll { endedDevices.contains($0.id) }
                localDevices = localDevices.filter { currentSimulatorRoots.contains($0.key) }
            }
            simulatorRootDevices = currentSimulatorDevices
            for process in processes where currentSimulatorRoots.contains(process.id) && (forClose || localDevices[process.id]?.deviceSetPath == nil) {
                if forClose { localDevices.removeValue(forKey: process.id) }
                if let folder = metadata[process.id]?.deviceFolder, let id = process.simulatorID {
                    localDevices[process.id] = Self.readDevice(at: folder, id: id, startedAt: process.startedAt)
                }
            }

            if !forClose, inventoryProbe == nil, rootsChanged || lastInventoryAttempt.map({ uptime - $0 >= 35 }) ?? true {
                refreshInventory(at: uptime)
            }
        }

        let localVerified = processListStatus == .complete && !currentSimulatorRoots.isEmpty && localDevices.count == currentSimulatorRoots.count
            && localDevices.values.allSatisfy { $0.deviceSetPath != nil }
        let remoteFresh = !forClose && !inventoryAttemptFailed && lastSuccessfulInventory.map { uptime - $0 <= 45 } == true
        let inventoryStatus: SimulatorInventoryStatus
        if remoteFresh || localVerified {
            inventoryStatus = .current
        } else if !forClose && (inventory != nil || !localDevices.isEmpty) {
            inventoryStatus = .stale
        } else if !forClose && inventoryProbe != nil {
            inventoryStatus = .refreshing
        } else {
            inventoryStatus = .unavailable
        }
        var devices = [String: RawSimulator]()
        for device in localDevices.values { devices[device.id] = device }
        let remoteDevices = forClose || (!remoteFresh && localVerified) ? [] : (inventory ?? [])
        for device in remoteDevices {
            let launch = processes.first { currentSimulatorRoots.contains($0.id) && $0.simulatorID == device.id }
            let previous = devices[device.id]
            devices[device.id] = RawSimulator(id: device.id, name: device.name, runtime: device.runtime,
                                              bootedAt: launch?.startedAt ?? previous?.bootedAt,
                                              deviceSetPath: previous?.deviceSetPath)
        }

        return RawSnapshot(
            date: now, uptime: uptime, pressure: pressure, physicalMemory: physicalMemory,
            compressedMemory: memory?.compressed, swapUsed: swapUsed, memoryDetails: memory?.details, systemCPU: systemCPU,
            processes: processes,
            simulators: devices.values.sorted { $0.id < $1.id },
            simulatorInventoryAvailable: inventoryStatus == .current,
            suspendedSincePreviousSample: suspended, processListStatus: processListStatus,
            simulatorInventoryStatus: inventoryStatus
        )
    }

    private func refreshInventory(at uptime: TimeInterval) {
        lastInventoryAttempt = uptime
        let roots = simulatorRoots
        inventoryProbe = Task.detached(priority: .utility) { [weak self] in
            let devices = await Self.listBootedDevices()
            await self?.finishInventory(devices, observedRoots: roots, startedAt: uptime)
        }
    }

    private func finishInventory(_ devices: [RawSimulator]?, observedRoots: Set<ProcessIdentity>, startedAt: TimeInterval) {
        inventoryProbe = nil
        guard observedRoots == simulatorRoots else {
            lastInventoryAttempt = nil
            return
        }
        inventoryAttemptFailed = devices == nil
        if let devices {
            inventory = devices
            lastSuccessfulInventory = startedAt
        }
    }

    private static func processIDs() -> (pids: [Int32], status: ProcessListStatus) {
        ProcessListEnumerator.read { buffer, byteCount in proc_listallpids(buffer, byteCount) }
    }

    private static func processStartDate(_ bsd: proc_bsdinfo) -> Date? {
        guard bsd.pbi_start_tvsec > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(bsd.pbi_start_tvsec) + Double(bsd.pbi_start_tvusec) / 1_000_000)
    }

    private static func sameUser(_ bsd: proc_bsdinfo) -> Bool {
        let user = getuid()
        return bsd.pbi_uid == user && bsd.pbi_ruid == user
    }

    public static func sameUserProcessStart(pid: Int32) -> Date? {
        guard pid > 1, pid != getpid() else { return nil }
        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size, sameUser(bsd) else { return nil }
        return processStartDate(bsd)
    }

    public static func processCloseIdentity(pid: Int32, startedAt: Date) -> CloseIdentity {
        guard pid > 1, pid != getpid() else { return .unavailable }
        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size else {
            return errno == ESRCH ? .ended : .unavailable
        }
        guard let actual = processStartDate(bsd) else { return .unavailable }
        guard sameUser(bsd), actual == startedAt else { return .changed }
        return bsd.pbi_status == SZOMB ? .ended : .matches
    }

    public static func pythonCloseIdentity(pid: Int32, startedAt: Date, executable: String) -> CloseIdentity {
        guard pid > 1, pid != getpid(), CloseTarget.isPythonExecutable(executable) else { return .unavailable }
        let identity = processCloseIdentity(pid: pid, startedAt: startedAt)
        guard identity == .matches else { return identity }
        guard let currentExecutable = executablePath(pid) else { return .unavailable }
        guard currentExecutable == executable, CloseTarget.isPythonExecutable(currentExecutable) else { return .changed }
        return processCloseIdentity(pid: pid, startedAt: startedAt)
    }

    private static func unmeasuredProcesses(pids: Set<Int32>) -> [RawProcess] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        var result = [RawProcess]()
        var unknown = pids
        if sysctl(&mib, 4, nil, &size, nil, 0) == 0 {
            let stride = MemoryLayout<kinfo_proc>.stride
            var entries = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 32)
            size = entries.count * stride
            let read = entries.withUnsafeMutableBytes { sysctl(&mib, 4, $0.baseAddress, &size, nil, 0) }
            if read == 0 {
                for index in 0..<min(size / stride, entries.count) {
                    let pid = entries[index].kp_proc.p_pid
                    guard unknown.remove(pid) != nil else { continue }
                    let name = string(from: &entries[index].kp_proc.p_comm)
                        ?? AppLanguage.current.text("Süreç \(pid)", "Process \(pid)")
                    let start = entries[index].kp_proc.p_un.__p_starttime
                    let date = start.tv_sec > 0 ? Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000) : nil
                    result.append(RawProcess(pid: pid, parentPID: entries[index].kp_eproc.e_ppid, startedAt: date,
                                             uid: entries[index].kp_eproc.e_ucred.cr_uid, name: name, executable: executablePath(pid)))
                }
                return result
            }
        }
        return pids.map {
            RawProcess(pid: $0, parentPID: 0, name: AppLanguage.current.text("Süreç \($0)", "Process \($0)"),
                       executable: executablePath($0))
        }
    }

    private static func string<T>(from storage: inout T) -> String? {
        withUnsafeBytes(of: &storage) { bytes in
            let value = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            return value.isEmpty ? nil : value
        }
    }

    private static func processName(_ pid: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: 256)
        let count = buffer.withUnsafeMutableBytes { proc_name(pid, $0.baseAddress, UInt32($0.count)) }
        guard count > 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }

    private static func executablePath(_ pid: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let count = buffer.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        guard count > 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }

    private static func workingDirectory(_ pid: Int32) -> String? {
        var paths = proc_vnodepathinfo()
        let size = MemoryLayout.size(ofValue: paths)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &paths, Int32(size)) == size else { return nil }
        return string(from: &paths.pvi_cdir.vip_path)
    }

    private static func basename(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    private static func inspect(pid: Int32, name: String, owned: Bool, uptime: TimeInterval) -> Metadata {
        let executable = executablePath(pid)
        var result = Metadata(name: name, executable: executable, checkedAt: uptime)
        let executableName = executable.map(basename) ?? name
        let lowerName = executableName.lowercased()
        let guest = executable.map { $0.contains("/RuntimeRoot/") || $0.contains("/CoreSimulator/Devices/") } ?? false
        let simulatorTool = lowerName == "launchd_sim" || lowerName.hasPrefix("sim") || lowerName.contains("xctest") || lowerName.hasSuffix("-runner")
        let developerTool = developerTools.contains(lowerName) || lowerName.hasPrefix("ffmpeg")
            || lowerName.hasPrefix("python") || lowerName.hasPrefix("npm")
        let developerPath = executable.map { $0.contains("/codex-cli/") || $0.contains("/Developer/usr/") } ?? false

        if owned && !guest && (developerTool || developerPath) { result.cwd = workingDirectory(pid) }
        if let executable, !guest { setAppMetadata(executable: executable, metadata: &result) }

        if owned && (guest || simulatorTool || developerTool || developerPath),
           let launch = launchMetadata(pid, readSimulatorEnvironment: guest || simulatorTool) {
            if let executable, CloseTarget.isPythonExecutable(executable), let mcp = PythonMCPArguments.evidence(launch.arguments) {
                result.isMCPProcess = true
                result.mcpServiceName = mcp.serviceName
            }
            let script = JavaScriptArguments.launchedScript(in: launch.arguments, executable: lowerName, cwd: result.cwd)
            result.executableScriptPath = script?.path
            if lowerName == "xcodebuild" {
                let evidence = XcodeArguments.evidence(in: launch.arguments)
                result.arguments = evidence.arguments
                if !evidence.actions.isDisjoint(with: ["test", "test-without-building"]) {
                    result.testDeviceID = destinationID(in: evidence.arguments)
                }
            } else {
                result.arguments = JavaScriptArguments.frontendArguments(
                    executable: lowerName, arguments: launch.arguments, script: script
                ) ?? filterArguments(launch.arguments, executable: lowerName)
            }
            let location = ([executable].compactMap { $0 } + launch.arguments).lazy.compactMap(deviceLocation).first
            if guest || simulatorTool {
                result.simulatorID = launch.simulatorID ?? location?.id
                if lowerName == "launchd_sim" {
                    result.deviceFolder = simulatorBootstrap(executable: executable, arguments: launch.arguments)?.folder
                }
                if launch.hasTestEnvironment { result.testDeviceID = result.simulatorID }
            }
        }
        return result
    }

    private static let developerTools: Set<String> = [
        "actool", "bash", "bun", "clang", "clang++", "codex", "deno", "docker", "electron", "esbuild", "fish",
        "go", "ibtool", "java", "ld", "make", "metal", "next", "node", "nodejs", "pnpm", "ruby", "rustc", "sh",
        "swift", "swift-build", "swift-driver", "swift-frontend", "swift-package", "swift-test", "swiftc", "vite",
        "webpack-dev-server", "xcodebuild", "xcrun", "yarn", "zsh"
    ]

    private static func setAppMetadata(executable: String, metadata: inout Metadata) {
        guard let marker = executable.range(of: ".app/Contents/MacOS/", options: .backwards),
              !executable[marker.upperBound...].contains("/") else { return }
        let bundlePath = String(executable[..<marker.lowerBound]) + ".app"
        guard let bundle = Bundle(path: bundlePath) else { return }
        metadata.bundleIdentifier = bundle.bundleIdentifier
        metadata.appName = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? basename(String(bundlePath.dropLast(4)))
    }

    private struct LaunchMetadata {
        let arguments: [String]
        let simulatorID: String?
        let hasTestEnvironment: Bool
    }

    private static func launchMetadata(_ pid: Int32, readSimulatorEnvironment: Bool) -> LaunchMetadata? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        // The kernel returns an argument count, executable, argv and environment in that order.
        // Only scoped evidence survives this call. The buffer is never logged or persisted.
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size >= MemoryLayout<Int32>.size, size <= 4_194_304 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        let read = bytes.withUnsafeMutableBytes { sysctl(&mib, 3, $0.baseAddress, &size, nil, 0) }
        guard read == 0, size >= MemoryLayout<Int32>.size else { return nil }
        let argc = bytes.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        guard (1...4096).contains(argc) else { return nil }

        var cursor = MemoryLayout<Int32>.size
        while cursor < size, bytes[cursor] != 0 { cursor += 1 }
        while cursor < size, bytes[cursor] == 0 { cursor += 1 }

        func nextField() -> ArraySlice<UInt8>? {
            guard cursor < size else { return nil }
            let start = cursor
            while cursor < size, bytes[cursor] != 0 { cursor += 1 }
            let field = bytes[start..<cursor]
            cursor += 1
            return field
        }

        var arguments = [String]()
        for index in 0..<argc {
            guard let field = nextField() else { return nil }
            if index > 0 { arguments.append(String(decoding: field, as: UTF8.self)) }
        }

        var simulatorID: String?
        var hasTestEnvironment = false
        if readSimulatorEnvironment {
            let idKey = Array("SIMULATOR_UDID=".utf8)
            let testKey = Array("XCTestConfigurationFilePath=".utf8)
            while let field = nextField(), !field.isEmpty {
                if field.starts(with: idKey) {
                    simulatorID = UUID(uuidString: String(decoding: field.dropFirst(idKey.count), as: UTF8.self))?.uuidString
                }
                if field.starts(with: testKey), field.count > testKey.count { hasTestEnvironment = true }
            }
        }
        return LaunchMetadata(arguments: arguments, simulatorID: simulatorID, hasTestEnvironment: hasTestEnvironment)
    }

    private static func destinationID(in arguments: [String]) -> String? {
        var matches = [String]()
        for (index, argument) in arguments.enumerated() {
            let destination: Substring
            if argument == "-destination", index + 1 < arguments.count {
                destination = arguments[index + 1][...]
            } else if argument.hasPrefix("-destination=") {
                destination = argument.dropFirst("-destination=".count)
            } else { continue }
            for field in destination.split(separator: ",") {
                let entry = field.trimmingCharacters(in: .whitespaces)
                if entry.hasPrefix("id="), let uuid = UUID(uuidString: String(entry.dropFirst(3))) {
                    matches.append(uuid.uuidString)
                }
            }
        }
        return Set(matches).count == 1 ? matches.first : nil
    }

    private static let projectFlags: Set<String> = [
        "-project", "-workspace", "-scheme", "-target", "-destination", "-xctestrun", "-sdk", "--project", "--workspace", "--package-path"
    ]
    private static let workTokens: Set<String> = [
        "build", "build-for-testing", "clean", "archive", "test", "test-without-building", "run", "dev", "development",
        "start", "serve", "preview", "--help", "-help", "-h", "--version", "-version", "-v", "-formats", "-codecs", "-i",
        "-showBuildSettings", "-showdestinations", "-list", "-showsdks", "-checkFirstLaunchStatus",
        "-resolvePackageDependencies", "-exportArchive", "-c", "-o", "--compile", "-frontend"
    ]
    private static let mediaExtensions: Set<String> = [
        "aac", "avi", "flac", "gif", "m4a", "m4v", "mkv", "mov", "mp3", "mp4", "mpeg", "mpg", "mxf", "ts", "wav", "webm"
    ]

    private static func filterArguments(_ arguments: [String], executable: String) -> [String] {
        var result = [String]()
        var keepValue = false
        var isMediaInput = false
        for argument in arguments {
            if isMediaInput {
                result.append("(girdi)")
                isMediaInput = false
                continue
            }
            if keepValue {
                result.append(argument)
                keepValue = false
                continue
            }
            if executable.hasPrefix("ffmpeg"), argument == "-i" {
                result.append(argument)
                isMediaInput = true
                continue
            }
            if projectFlags.contains(argument) {
                result.append(argument)
                keepValue = true
                continue
            }
            let lower = argument.lowercased()
            if workTokens.contains(argument) || projectFlags.contains(where: { argument.hasPrefix($0 + "=") })
                || lower.hasSuffix(".xcodeproj") || lower.hasSuffix(".xcworkspace") || lower.hasSuffix(".xctestrun") || lower.hasSuffix(".xcconfig")
                || lower.contains("node_modules/vite") || lower.contains("node_modules/next")
                || lower.contains("next-server") || lower.contains("/.bin/vite") || lower.contains("webpack-dev-server") || lower.contains("react-scripts")
                || (executable.hasPrefix("ffmpeg") && mediaExtensions.contains((lower as NSString).pathExtension)) {
                result.append(argument)
            }
        }
        return result
    }

    private static func deviceLocation(in path: String) -> (id: String, folder: URL)? {
        // launchd_sim carries the path to its device bootstrap plist. Custom device sets can live elsewhere.
        let components = (path as NSString).pathComponents
        guard path.hasPrefix("/"), components.count >= 4 else { return nil }
        for index in 1..<(components.count - 1) where components[index + 1] == "data" {
            guard let uuid = UUID(uuidString: components[index]) else { continue }
            let isBootstrap = components.suffix(3).elementsEqual(["var", "run", "launchd_bootstrap.plist"])
            let isDefaultSet = index >= 2 && components[index - 1] == "Devices" && components[index - 2] == "CoreSimulator"
            guard isBootstrap || isDefaultSet else { continue }
            let folder = NSString.path(withComponents: Array(components[...index]))
            return (uuid.uuidString, URL(fileURLWithPath: folder, isDirectory: true))
        }
        return nil
    }

    private struct DeviceInfo: Decodable {
        let name: String
        let runtime: String
        let UDID: String
        let state: Int?
    }

    private static func readDevice(at folder: URL, id: String, startedAt: Date?) -> RawSimulator? {
        let url = folder.appendingPathComponent("device.plist")
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 1_048_576,
              let data = try? Data(contentsOf: url),
              let info = try? PropertyListDecoder().decode(DeviceInfo.self, from: data),
              UUID(uuidString: info.UDID)?.uuidString == id else { return nil }
        // The local plist booted state comes from CoreSimulator. The close driver confirms it with simctl again.
        let deviceSetPath = info.state == 3 ? deviceSet(of: folder) : nil
        return RawSimulator(id: id, name: info.name, runtime: runtimeName(info.runtime), bootedAt: startedAt, deviceSetPath: deviceSetPath)
    }

    private static func deviceSet(of folder: URL) -> String {
        folder.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func simulatorBootstrap(executable: String?, arguments: [String]) -> (id: String, folder: URL)? {
        guard let executable, basename(executable) == "launchd_sim",
              executable.contains("/CoreSimulator/Profiles/Runtimes/"), executable.contains("/RuntimeRoot/") else { return nil }
        let paths = arguments.filter { $0.hasSuffix("/data/var/run/launchd_bootstrap.plist") }
        guard paths.count == 1, let path = paths.first else { return nil }
        return deviceLocation(in: path)
    }

    public static func simulatorCloseIdentity(id: UUID, launcherPID: Int32, startedAt: Date, deviceSetPath: String) -> CloseIdentity {
        let state = processCloseIdentity(pid: launcherPID, startedAt: startedAt)
        guard state == .matches else { return state }
        guard let launch = launchMetadata(launcherPID, readSimulatorEnvironment: false),
              let device = simulatorBootstrap(executable: executablePath(launcherPID), arguments: launch.arguments),
              device.id == id.uuidString, deviceSet(of: device.folder) == deviceSetPath,
              FileManager.default.fileExists(atPath: URL(fileURLWithPath: deviceSetPath).appendingPathComponent("device_set.plist").path)
        else { return .unavailable }
        guard let verified = readDevice(at: device.folder, id: device.id, startedAt: startedAt),
              verified.deviceSetPath == deviceSetPath else { return .unavailable }
        return processCloseIdentity(pid: launcherPID, startedAt: startedAt)
    }

    private struct SimulatorList: Decodable {
        struct Device: Decodable {
            let udid: String
            let name: String
            let state: String
            let dataPath: String?
        }
        let devices: [String: [Device]]
    }

    public static func simulatorState(in output: Data, id: UUID, deviceSetPath: String) -> String? {
        guard let list = try? JSONDecoder().decode(SimulatorList.self, from: output) else { return nil }
        let matches = list.devices.values.flatMap { $0 }.filter { UUID(uuidString: $0.udid) == id }
        guard matches.count == 1, let device = matches.first,
              let dataPath = device.dataPath, dataPath.hasPrefix("/") else { return nil }
        let data = URL(fileURLWithPath: dataPath, isDirectory: true).standardizedFileURL
        let folder = data.deletingLastPathComponent()
        guard data.lastPathComponent == "data", UUID(uuidString: folder.lastPathComponent) == id,
              deviceSet(of: folder) == deviceSetPath else { return nil }
        return device.state
    }

    private static func listBootedDevices() async -> [RawSimulator]? {
        guard let data = await SimctlTool.bootedInventory(),
              let list = try? JSONDecoder().decode(SimulatorList.self, from: data) else { return nil }
        return list.devices.flatMap { runtime, devices in
            devices.compactMap { device in
                guard device.state == "Booted", let id = UUID(uuidString: device.udid)?.uuidString else { return nil }
                return RawSimulator(id: id, name: device.name, runtime: runtimeName(runtime))
            }
        }
    }

    private static func runtimeName(_ identifier: String) -> String {
        let value = identifier.replacingOccurrences(of: "com.apple.CoreSimulator.SimRuntime.", with: "")
        let components = value.split(separator: "-")
        guard let platform = components.first, components.count > 1 else { return value }
        return "\(platform) \(components.dropFirst().joined(separator: "."))"
    }

    private static func pressure() -> MemoryPressure? {
        var level: Int32 = 0
        var size = MemoryLayout.size(ofValue: level)
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return nil }
        return MemoryPressure(rawValue: Int(level))
    }

    private func readMemory(host: host_t) -> (compressed: UInt64, details: SystemMemoryDetails)? {
        var statistics = vm_statistics64_data_t()
        let count = MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        var words = mach_msg_type_number_t(count)
        let status = withUnsafeMutablePointer(to: &statistics) {
            $0.withMemoryRebound(to: integer_t.self, capacity: count) {
                host_statistics64(host, HOST_VM_INFO64, $0, &words)
            }
        }
        guard status == KERN_SUCCESS, words == count else { return nil }

        let anonymous = UInt64(statistics.internal_page_count)
        let purgeable = UInt64(statistics.purgeable_count)
        let wired = UInt64(statistics.wire_count) * kernelPageSize
        let compressed = UInt64(statistics.compressor_page_count) * kernelPageSize
        // Estimate non-purgeable pageable anonymous RAM plus wired RAM and the resident compressor.
        // File-backed pages and currently allocated swap are distinct kernel measurements.
        let appPages = anonymous - min(anonymous, purgeable)
        let used = min(physicalMemory, appPages * kernelPageSize + wired + compressed)
        let details = SystemMemoryDetails(
            usedEstimate: used, wiredBytes: min(physicalMemory, wired),
            fileBackedBytes: min(physicalMemory, UInt64(statistics.external_page_count) * kernelPageSize),
            swapInBytes: swapPageBytes(statistics.swapins), swapOutBytes: swapPageBytes(statistics.swapouts)
        )
        return (min(physicalMemory, compressed), details)
    }

    private func swapPageBytes(_ pages: UInt64) -> UInt64 {
        let (bytes, overflow) = pages.multipliedReportingOverflow(by: kernelPageSize)
        return overflow ? UInt64.max : bytes
    }

    private static func hostCPU(_ host: host_t) -> host_cpu_load_info_data_t? {
        var load = host_cpu_load_info_data_t()
        let count = MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride
        var words = mach_msg_type_number_t(count)
        let status = withUnsafeMutablePointer(to: &load) {
            $0.withMemoryRebound(to: integer_t.self, capacity: count) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &words)
            }
        }
        return status == KERN_SUCCESS && words == count ? load : nil
    }

    private static func cpuPercentage(from previous: host_cpu_load_info_data_t, to current: host_cpu_load_info_data_t) -> Double? {
        // Mach orders these cumulative ticks as user, system, idle, then nice.
        let (oldUser, oldSystem, oldIdle, oldNice) = previous.cpu_ticks
        let (user, system, idle, nice) = current.cpu_ticks
        let busy = UInt64(user &- oldUser) + UInt64(system &- oldSystem) + UInt64(nice &- oldNice)
        let ticks = busy + UInt64(idle &- oldIdle)
        guard ticks > 0 else { return nil }
        return Double(busy) * 100 / Double(ticks)
    }

    private static func swapUsed() -> UInt64? {
        var usage = xsw_usage()
        var size = MemoryLayout.size(ofValue: usage)
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return usage.xsu_used
    }
}

public enum SimctlTool {
    public static func resolve() -> URL? {
        // Xcode can ship a shell launcher that runs first-launch setup. Only accept the signed binary.
        let installed = URL(fileURLWithPath: "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/bin/simctl")
        if isAppleSimctl(installed) { return installed }

        var developers: [URL] = []
        if let selected = try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link") {
            developers.append(URL(fileURLWithPath: selected, isDirectory: true))
        }
        let applications = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let entries = (try? FileManager.default.contentsOfDirectory(at: applications, includingPropertiesForKeys: nil)) ?? []
        developers.append(contentsOf: entries.filter { $0.lastPathComponent.hasPrefix("Xcode") && $0.pathExtension == "app" }
            .sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending }
            .map { $0.appendingPathComponent("Contents/Developer") })
        return developers.lazy.map { $0.appendingPathComponent("usr/bin/simctl") }.first(where: isAppleSimctl)
    }

    private static func isAppleSimctl(_ url: URL) -> Bool {
        guard FileManager.default.isExecutableFile(atPath: url.path),
              let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4), Self.machOHeaders.contains(Array(header)) else { return false }
        let flags = SecCSFlags(rawValue: 0)
        var signature: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(url as CFURL, flags, &signature) == errSecSuccess, let signature,
              SecRequirementCreateWithString("identifier \"com.apple.CoreSimulator.simctl\" and anchor apple" as CFString,
                                             flags, &requirement) == errSecSuccess, let requirement else { return false }
        return SecStaticCodeCheckValidity(signature, flags, requirement) == errSecSuccess
    }

    private static let machOHeaders: [[UInt8]] = [
        [0xcf, 0xfa, 0xed, 0xfe], [0xfe, 0xed, 0xfa, 0xcf], [0xca, 0xfe, 0xba, 0xbe], [0xca, 0xfe, 0xba, 0xbf]
    ]

    fileprivate static func bootedInventory() async -> Data? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: readBootedInventory())
            }
        }
    }

    private static func readBootedInventory() -> Data? {
        guard let tool = resolve() else { return nil }
        let child = Process()
        let pipe = Pipe()
        let output = pipe.fileHandleForReading
        let fd = output.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 else { return nil }

        child.executableURL = tool
        child.arguments = ["list", "devices", "booted", "--json"]
        child.standardOutput = pipe
        child.standardError = FileHandle.nullDevice
        child.standardInput = FileHandle.nullDevice
        do { try child.run() } catch { return nil }
        defer {
            if child.isRunning { child.terminate() }
            try? output.close()
        }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        var bytes = [UInt8](repeating: 0, count: 8_192)
        var data = Data()
        while clock.now < deadline {
            let count = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                guard data.count + count <= 1_048_576 else { return nil }
                data.append(contentsOf: bytes.prefix(count))
            } else if count == 0, !child.isRunning {
                return child.terminationStatus == 0 ? data : nil
            } else {
                if count < 0, errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR { return nil }
                usleep(15_000)
            }
        }
        return nil
    }
}

enum ProcessListEnumerator {
    static func read(
        maximumCapacity: Int = 131_072, query: (UnsafeMutableRawPointer?, Int32) -> Int32
    ) -> (pids: [Int32], status: ProcessListStatus) {
        let estimated = Int(query(nil, 0))
        var capacity = min(maximumCapacity, max(64, estimated + 32))
        var partial: [Int32] = []
        for _ in 0..<4 {
            var buffer = [Int32](repeating: 0, count: capacity)
            let count = buffer.withUnsafeMutableBytes { bytes in
                Int(query(bytes.baseAddress, Int32(bytes.count)))
            }
            guard count > 0 else { break }
            let pids = buffer.prefix(min(count, capacity)).filter { $0 > 0 }
            if count < capacity, !pids.isEmpty { return (pids, .complete) }
            if !pids.isEmpty { partial = pids }
            guard capacity < maximumCapacity else { break }
            capacity = min(maximumCapacity, capacity * 2)
        }
        return (partial, partial.isEmpty ? .unavailable : .partial)
    }
}

enum JavaScriptArguments {
    struct Script {
        let path: String
        let arguments: ArraySlice<String>
    }

    static func script(in arguments: [String], executable: String, cwd: String?) -> String? {
        launchedScript(in: arguments, executable: executable, cwd: cwd)?.path
    }

    static func launchedScript(in arguments: [String], executable: String, cwd: String?) -> Script? {
        var operands = arguments[...]
        switch executable {
        case "node", "nodejs": break
        case "bun": if operands.first == "run" { _ = operands.popFirst() }
        case "deno": guard operands.popFirst() == "run" else { return nil }
        default: return nil
        }

        while let arg = operands.popFirst() {
            if arg == "--", let script = operands.popFirst() {
                return fileOperand(script, cwd: cwd).map { Script(path: $0, arguments: operands) }
            }
            if arg == "-" || ["-e", "--eval", "-p", "--print", "--run"].contains(arg)
                || arg.hasPrefix("--eval=") || arg.hasPrefix("--print=") || arg.hasPrefix("--run=")
                || (arg.hasPrefix("-e") && !arg.hasPrefix("--")) || (arg.hasPrefix("-p") && !arg.hasPrefix("--")) {
                return nil
            }
            if ["-r", "--require", "--import", "--loader", "--experimental-loader", "--conditions",
                "--env-file", "--env-file-if-exists", "--config", "--cwd"].contains(arg) {
                _ = operands.popFirst()
            } else if !arg.hasPrefix("-") {
                return fileOperand(arg, cwd: cwd).map { Script(path: $0, arguments: operands) }
            }
        }
        return nil
    }

    static func frontendArguments(executable: String, arguments: [String], script: Script?) -> [String]? {
        if ["vite", "next", "webpack-dev-server", "react-scripts"].contains(executable) {
            return frontendCommand(in: arguments[...])
        }
        guard ["node", "nodejs", "bun", "deno"].contains(executable) else { return nil }
        if let first = arguments.first, first == "next-server" || first.hasPrefix("next-server (") { return ["next-server"] }
        if let script, isFrontendScript(script.path) { return [script.path] + frontendCommand(in: script.arguments) }
        return executable == "bun" ? nil : []
    }

    private static func frontendCommand(in operands: ArraySlice<String>) -> [String] {
        let inspection: Set<String> = ["--help", "-help", "-h", "--version", "-version"]
        if let option = operands.first(where: { inspection.contains($0) }) { return [option] }
        let commands: Set<String> = ["build", "dev", "start", "preview", "serve", "test"]
        if let first = operands.first, commands.contains(first) { return [first] }
        return []
    }

    private static func isFrontendScript(_ path: String) -> Bool {
        ["/.bin/vite", "/.bin/next", "/.bin/webpack-dev-server", "/.bin/react-scripts", "/vite/bin/vite.js",
         "/next/dist/bin/next", "/webpack-dev-server/bin/webpack-dev-server.js", "/react-scripts/bin/react-scripts.js"].contains {
            path.hasSuffix($0)
        } || path.contains("/react-scripts/scripts/")
    }

    private static func fileOperand(_ operand: String, cwd: String?) -> String? {
        guard !operand.contains("://") else { return nil }
        let path = operand as NSString
        let extensions = ["js", "mjs", "cjs", "jsx", "ts", "mts", "cts", "tsx"]
        guard extensions.contains(path.pathExtension.lowercased()) || isFrontendScript(operand) else { return nil }
        if operand.hasPrefix("/") { return path.standardizingPath }
        guard let cwd else { return nil }
        return ((cwd as NSString).appendingPathComponent(operand) as NSString).standardizingPath
    }
}

enum PythonMCPArguments {
    struct Match {
        let serviceName: String?
    }

    static func matches(_ arguments: [String]) -> Bool {
        evidence(arguments) != nil
    }

    static func evidence(_ arguments: [String]) -> Match? {
        var remaining = arguments[...]
        while let argument = remaining.popFirst() {
            if argument == "-m" { return remaining.first.flatMap(moduleEvidence) }
            if argument == "--" { return remaining.first.flatMap(scriptEvidence) }
            if argument == "-" || argument.hasPrefix("-c") { return nil }
            if argument.hasPrefix("-m") { return moduleEvidence(String(argument.dropFirst(2))) }
            if argument == "-W" || argument == "-X" || argument == "--check-hash-based-pycs" {
                _ = remaining.popFirst()
                continue
            }
            if !argument.hasPrefix("-") { return scriptEvidence(argument) }
        }
        return nil
    }

    private static func moduleEvidence(_ module: String) -> Match? {
        guard let root = module.split(separator: ".").first,
              root == "mcp" || root == "fastmcp" || root == "mcp_server" || root.hasPrefix("mcp_server_") else { return nil }
        return Match(serviceName: nil)
    }

    private static func scriptEvidence(_ script: String) -> Match? {
        let components = (script as NSString).pathComponents
        let path = components.map { $0.lowercased().replacingOccurrences(of: "_", with: "-") }
        guard let name = path.last else { return nil }
        let scriptName = name.hasSuffix(".py") ? String(name.dropLast(3)) : name
        if scriptName == "mcp-server" || scriptName.hasPrefix("mcp-server-") || scriptName.hasSuffix("-mcp-server") {
            return Match(serviceName: nil)
        }
        guard ["server.py", "main.py", "--main--.py"].contains(name) else { return nil }
        let parents = path.dropLast().suffix(3)
        let isMCP = parents.contains { folder in
            folder == "mcp" || folder == "fastmcp" || folder == "mcp-servers" || folder.hasPrefix("mcp-server-") || folder.hasSuffix("-mcp")
        }
        guard isMCP else { return nil }
        let isDaVinciResolve = components.dropLast().suffix(3).contains("davinci-resolve-mcp")
        return Match(serviceName: isDaVinciResolve ? "DaVinci Resolve MCP" : nil)
    }
}

enum XcodeArguments {
    private static let actions: Set<String> = [
        "build", "build-for-testing", "analyze", "archive", "test", "test-without-building", "docbuild", "installsrc", "install", "clean"
    ]

    private static let evidenceOptions: Set<String> = ["-project", "-workspace", "-target", "-scheme", "-destination", "-xctestrun", "-sdk", "-xcconfig"]

    private static let otherValueOptions: Set<String> = [
        "-arch", "-archivepath", "-authenticationkeyid", "-authenticationkeyissuerid", "-authenticationkeypath",
        "-clonedsourcedirpath", "-collect-test-diagnostics", "-configuration", "-default-test-execution-time-allowance",
        "-deriveddatapath", "-destination-timeout", "-enableaddresssanitizer", "-enablecodecoverage", "-enablethreadsanitizer",
        "-enableundefinedbehaviorsanitizer", "-exportlanguage", "-exportoptionsplist", "-exportpath", "-localizationpath",
        "-maximum-concurrent-test-device-destinations", "-maximum-concurrent-test-simulator-destinations",
        "-maximum-parallel-testing-workers", "-maximum-test-execution-time-allowance", "-only-test-configuration",
        "-only-testing", "-packagecachedir", "-parallel-testing-enabled", "-parallel-testing-worker-count", "-resultbundlepath",
        "-resultbundleversion", "-resultstreampath", "-skip-test-configuration", "-skip-testing",
        "-test-enumeration-format", "-test-enumeration-output-path", "-test-enumeration-style", "-test-iterations",
        "-test-repetition-relaunch-enabled", "-test-timeouts-enabled", "-testlanguage", "-testplan", "-testproductspath",
        "-testregion", "-toolchain"
    ]

    private static let inspectionFlags: Set<String> = [
        "-help", "--help", "-h", "-usage", "-version", "--version", "-list", "-showsdks", "-showdestinations",
        "-showbuildsettings", "-showtestplans", "-checkfirstlaunchstatus", "-runfirstlaunch", "-resolvepackagedependencies",
        "-enumerate-tests", "-exportarchive", "-exportnotarizedapp", "-exportlocalizations", "-importlocalizations"
    ]

    static func actions(in arguments: [String]) -> Set<String> {
        evidence(in: arguments).actions
    }

    static func isInspection(in arguments: [String]) -> Bool {
        evidence(in: arguments).isInspection
    }

    static func evidence(in arguments: [String]) -> (arguments: [String], actions: Set<String>, isInspection: Bool) {
        var retained = [String]()
        var recognized = Set<String>()
        var hasInspection = false
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            index += 1
            let lower = argument.lowercased()

            if lower.hasPrefix("-") {
                let option = String(lower.prefix { $0 != "=" })
                let retainValue = evidenceOptions.contains(option)
                let inspection = inspectionFlags.contains(option)
                if inspection { hasInspection = true }
                if retainValue || inspection { retained.append(argument) }
                if (retainValue || otherValueOptions.contains(option)), lower == option, index < arguments.count {
                    if retainValue { retained.append(arguments[index]) }
                    index += 1
                }
            } else if actions.contains(lower) {
                retained.append(lower)
                recognized.insert(lower)
            } else if lower.hasSuffix(".xcodeproj") || lower.hasSuffix(".xcworkspace") || lower.hasSuffix(".xctestrun") {
                retained.append(argument)
            }
        }
        return (retained, hasInspection ? [] : recognized, hasInspection)
    }
}
