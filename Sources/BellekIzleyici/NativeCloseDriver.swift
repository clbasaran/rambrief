import AppKit
import BellekCore
import Darwin
import Foundation

actor NativeCloseDriver {
    private enum ApplicationRequest {
        case sent(NSRunningApplication)
        case completed(CloseOutcome)
    }

    private enum SimctlResult: Sendable {
        case exited(Int32, Data?)
        case unavailable
        case timedOut
    }

    private var actionsInProgress = Set<CloseTarget>()
    private var simulatorCommandsInProgress = Set<CloseTarget>()

    static func commandStatus(elapsed: Duration) -> CloseOutcome {
        elapsed >= .seconds(25) ? .simulatorTimedOut : .pending
    }

    private func commandRunning(_ target: CloseTarget) -> Bool {
        guard case let .simulator(id, _, _, path) = target else { return false }
        return simulatorCommandsInProgress.contains {
            guard case let .simulator(otherID, _, _, otherPath) = $0 else { return false }
            return id == otherID && path == otherPath
        }
    }
    private var pendingSince: [CloseTarget: ContinuousClock.Instant] = [:]
    init() {}

    #if DEBUG
    init(stalled target: CloseTarget, elapsed: Duration) {
        pendingSince[target] = ContinuousClock.now.advanced(by: .zero - elapsed)
        simulatorCommandsInProgress.insert(target)
    }
    #endif

    private static let protectedApplicationIDs: Set<String> = [
        "com.apple.finder", "com.apple.dock", "com.apple.loginwindow", "com.apple.systemuiserver",
        "com.apple.controlcenter", "com.apple.notificationcenterui", "com.apple.windowmanager",
        "com.apple.iphonesimulator", "com.apple.dt.devices"
    ]

    @MainActor
    static func availableApplicationPIDs() -> Set<Int32> {
        Set(NSWorkspace.shared.runningApplications.lazy.filter { app in
            canRequestQuit(app) && SystemSampler.sameUserProcessStart(pid: app.processIdentifier) != nil
        }.map(\.processIdentifier))
    }

    func close(
        _ target: CloseTarget, recheckSimulatorActivity: @Sendable () async -> CloseOutcome?
    ) async -> CloseOutcome {
        let now = ContinuousClock.now
        pendingSince = pendingSince.filter {
            $0.key == target || simulatorCommandsInProgress.contains($0.key) || $0.value.duration(to: now) < .seconds(120)
        }
        if commandRunning(target) && pendingSince[target] == nil { return .unavailable }
        if pendingSince[target] != nil {
            let status = await checkPending(target)
            guard status == .stillRunning else { return status }
        }
        guard !commandRunning(target), actionsInProgress.insert(target).inserted else {
            return target.isProcess ? .processPending : .pending
        }
        defer { actionsInProgress.remove(target) }
        guard !Task.isCancelled else { return .unavailable }

        let outcome: CloseOutcome
        switch target {
        case let .application(pid, startedAt):
            outcome = await Self.closeApplication(pid: pid, startedAt: startedAt)
        case let .simulator(id, launcherPID, startedAt, deviceSetPath):
            outcome = await closeSimulator(
                id: id, launcherPID: launcherPID, startedAt: startedAt, deviceSetPath: deviceSetPath,
                target: target, recheckActivity: recheckSimulatorActivity
            )
        case let .process(pid, startedAt, executable):
            outcome = await Self.stopPythonProcess(pid: pid, startedAt: startedAt, executable: executable)
        }
        if outcome.isPending { pendingSince[target] = ContinuousClock.now }
        return outcome
    }

    func checkPending(_ target: CloseTarget) async -> CloseOutcome {
        guard let sent = pendingSince[target] else { return .unavailable }
        if commandRunning(target) {
            let status = Self.commandStatus(elapsed: sent.duration(to: .now))
            guard status == .simulatorTimedOut else { return status }
            // Only inspect the recorded launcher's identity. No second simctl
            // operation is necessary while the original command is outstanding.
            if case let .simulator(_, pid, startedAt, _) = target {
                let identity = SystemSampler.processCloseIdentity(pid: pid, startedAt: startedAt)
                if identity == .matches { return .simulatorStillBooted }
            }
            return status
        }
        let identity: SystemSampler.CloseIdentity
        switch target {
        case let .application(pid, startedAt), let .simulator(_, pid, startedAt, _):
            identity = SystemSampler.processCloseIdentity(pid: pid, startedAt: startedAt)
        case let .process(pid, startedAt, executable):
            identity = SystemSampler.pythonCloseIdentity(pid: pid, startedAt: startedAt, executable: executable)
        }

        switch identity {
        case .ended, .changed:
            if case let .simulator(id, _, _, deviceSetPath) = target {
                let state: String?
                if let tool = SimctlTool.resolve() {
                    state = await Self.simulatorState(id: id, deviceSetPath: deviceSetPath, tool: tool)
                } else {
                    state = nil
                }
                guard pendingSince[target] == sent else { return .unavailable }
                if state == "Shutdown" {
                    pendingSince.removeValue(forKey: target)
                    return .closed
                }
                if state == "Booted" {
                    pendingSince.removeValue(forKey: target)
                    return .identityChanged
                }
                if sent.duration(to: .now) >= .seconds(25) {
                    pendingSince.removeValue(forKey: target)
                    return .unavailable
                }
                return .pending
            }
            pendingSince.removeValue(forKey: target)
            return identity == .ended ? .closed : .identityChanged
        case .matches, .unavailable:
            break
        }
        guard sent.duration(to: .now) >= .seconds(25) else {
            return target.isProcess ? .processPending : .pending
        }
        pendingSince.removeValue(forKey: target)
        return identity == .matches ? .stillRunning : .unavailable
    }

    private static func stopPythonProcess(pid: Int32, startedAt: Date, executable: String) async -> CloseOutcome {
        guard pid > 1, pid != getpid(), !Task.isCancelled else { return .unavailable }
        let isRegularApplication = await MainActor.run {
            NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular
        }
        guard !isRegularApplication, !Task.isCancelled else { return .unavailable }
        switch SystemSampler.pythonCloseIdentity(pid: pid, startedAt: startedAt, executable: executable) {
        case .ended: return .alreadyClosed
        case .changed: return .identityChanged
        case .unavailable: return .unavailable
        case .matches: break
        }

        guard Darwin.kill(pid, SIGTERM) == 0 else {
            switch errno {
            case ESRCH: return .alreadyClosed
            case EPERM, EACCES: return .rejected
            default: return .failed
            }
        }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        repeat {
            switch SystemSampler.processCloseIdentity(pid: pid, startedAt: startedAt) {
            case .ended: return .closed
            case .changed: return .identityChanged
            case .matches, .unavailable: break
            }
            do { try await Task.sleep(for: .milliseconds(200)) } catch { break }
        } while clock.now < deadline
        return .processPending
    }

    @MainActor
    private static func canRequestQuit(_ app: NSRunningApplication) -> Bool {
        guard app.processIdentifier > 1, app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              app.activationPolicy == .regular, app.isFinishedLaunching, !app.isTerminated,
              app.bundleURL?.pathExtension.lowercased() == "app",
              let identifier = app.bundleIdentifier?.lowercased() else { return false }
        return !protectedApplicationIDs.contains(identifier)
    }

    @MainActor
    private static func requestApplicationQuit(pid: Int32, startedAt: Date) -> ApplicationRequest {
        let app = NSRunningApplication(processIdentifier: pid)
        switch SystemSampler.processCloseIdentity(pid: pid, startedAt: startedAt) {
        case .ended: return .completed(.alreadyClosed)
        case .changed: return .completed(.identityChanged)
        case .unavailable: return .completed(.unavailable)
        case .matches: break
        }
        guard !Task.isCancelled, let app, canRequestQuit(app),
              NSRunningApplication(processIdentifier: pid)?.isEqual(app) == true else {
            return .completed(.unavailable)
        }
        guard app.terminate() else {
            return .completed(app.isTerminated ? .alreadyClosed : .rejected)
        }
        return .sent(app)
    }

    private static func closeApplication(pid: Int32, startedAt: Date) async -> CloseOutcome {
        switch await requestApplicationQuit(pid: pid, startedAt: startedAt) {
        case let .completed(result):
            return result
        case let .sent(app):
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(5))
            while clock.now < deadline {
                if app.isTerminated { return .closed }
                do { try await Task.sleep(for: .milliseconds(200)) } catch { break }
            }
            return app.isTerminated ? .closed : .pending
        }
    }

    private func closeSimulator(
        id: UUID, launcherPID: Int32, startedAt: Date, deviceSetPath: String, target: CloseTarget,
        recheckActivity: @Sendable () async -> CloseOutcome?
    ) async -> CloseOutcome {
        guard let tool = SimctlTool.resolve(), deviceSetPath.hasPrefix("/"), !deviceSetPath.contains("\0") else {
            return .unavailable
        }

        let identity = SystemSampler.simulatorCloseIdentity(id: id, launcherPID: launcherPID, startedAt: startedAt,
                                                             deviceSetPath: deviceSetPath)
        switch identity {
        case .matches: break
        case .ended: return .alreadyClosed
        case .changed: return .identityChanged
        case .unavailable: return .unavailable
        }
        guard await Self.simulatorState(id: id, deviceSetPath: deviceSetPath, tool: tool) == "Booted" else { return .unavailable }
        if let failure = await recheckActivity() { return failure }

        let rechecked = SystemSampler.simulatorCloseIdentity(id: id, launcherPID: launcherPID, startedAt: startedAt,
                                                             deviceSetPath: deviceSetPath)
        guard !Task.isCancelled else { return .unavailable }
        switch rechecked {
        case .matches: break
        case .ended: return .alreadyClosed
        case .changed: return .identityChanged
        case .unavailable: return .unavailable
        }

        guard !commandRunning(target) else { return .unavailable }
        simulatorCommandsInProgress.insert(target)
        let result = await Self.runSimctl(tool, arguments: ["--set", deviceSetPath, "shutdown", id.uuidString],
                                          timeout: .seconds(6), captureOutput: false) { [weak self] in
            await self?.simulatorCommandFinished(target)
        }
        switch result {
        case .timedOut: return .pending
        case .unavailable: return .failed
        case let .exited(code, _):
            let after = await Self.simulatorState(id: id, deviceSetPath: deviceSetPath, tool: tool)
            let current = SystemSampler.processCloseIdentity(pid: launcherPID, startedAt: startedAt)
            if after == "Shutdown", current == .ended || current == .changed { return .closed }
            if current == .changed { return .identityChanged }
            return code == 0 ? .pending : .failed
        }
    }

    private func simulatorCommandFinished(_ target: CloseTarget) {
        simulatorCommandsInProgress.remove(target)
    }

    private static func simulatorState(id: UUID, deviceSetPath: String, tool: URL) async -> String? {
        let result = await runSimctl(tool, arguments: ["--set", deviceSetPath, "list", "devices", id.uuidString, "--json"],
                                     timeout: .seconds(3), captureOutput: true)
        guard case let .exited(0, output?) = result else { return nil }
        return SystemSampler.simulatorState(in: output, id: id, deviceSetPath: deviceSetPath)
    }

    private static func runSimctl(
        _ tool: URL, arguments: [String], timeout: Duration, captureOutput: Bool,
        onExit: (@Sendable () async -> Void)? = nil
    ) async -> SimctlResult {
        let process = Process()
        let pipe = captureOutput ? Pipe() : nil
        process.executableURL = tool
        process.arguments = arguments
        process.standardOutput = pipe.map { $0 as Any } ?? FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        let (events, continuation) = AsyncStream.makeStream(of: SimctlResult.self, bufferingPolicy: .bufferingOldest(1))
        do {
            try process.run()
        } catch {
            await onExit?()
            return .unavailable
        }

        DispatchQueue.global(qos: .utility).async {
            let output = try? pipe?.fileHandleForReading.readToEnd()
            process.waitUntilExit()
            continuation.yield(.exited(process.terminationStatus, output))
            continuation.finish()
            if let onExit { Task { await onExit() } }
        }

        let timer = Task {
            do { try await Task.sleep(for: timeout) } catch { return }
            continuation.yield(.timedOut)
            continuation.finish()
        }
        defer { timer.cancel() }
        let result = await events.first(where: { _ in true }) ?? .timedOut
        if case .timedOut = result, captureOutput, process.isRunning {
            process.terminate()
        }
        return result
    }
}
