import AppKit
import BellekCore
import SwiftUI

@main
struct BellekIzleyiciApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @AppStorage("InterfaceLanguage") private var language: AppLanguage = .initial()

    var body: some Scene {
        Window(windowTitle, id: "ram-brief") {
            Group {
                #if DEBUG
                if ControlledPreview.enabled {
                    ControlledPreviewWindow(language: language)
                        .preferredColorScheme(ControlledPreview.light ? .light : .dark)
                        .frame(minWidth: 740, minHeight: 520)
                } else {
                    MonitorWindow()
                }
                #else
                MonitorWindow()
                #endif
            }
            .environment(\.appLanguage, language)
            .environment(\.locale, language.locale)
        }
        .defaultSize(width: 960, height: 750)
        .windowResizability(.contentMinSize)
        .commands {
            DashboardCommands(language: language)
            CommandMenu(language.text("Dil", "Language")) {
                Picker(language.text("Arayüz dili", "Interface language"), selection: $language) {
                    Text("Türkçe").tag(AppLanguage.turkish)
                    Text("English").tag(AppLanguage.english)
                }
                .pickerStyle(.inline)
            }
        }
    }

    private var windowTitle: String {
        #if DEBUG
        if ControlledPreview.enabled {
            return language.text("\(ProductIdentity.name) (kontrollü örnek)", "\(ProductIdentity.name) (sample preview)")
        }
        #endif
        return ProductIdentity.name
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@MainActor
@Observable
final class MonitorModel {
    private static let projectKey = "MonitoredProjectFolders"
    private let service = MonitorService()
    private let closeDriver = NativeCloseDriver()
    private let defaults = UserDefaults.standard
    private var isVisible = false
    private var isAwake = true
    @ObservationIgnored private var freshnessWatch: Task<Void, Never>?
    @ObservationIgnored private var closingGroups = false

    private(set) var reading: MonitorReading?
    private(set) var readingLanguage: AppLanguage?
    private(set) var monitoringState: MonitoringState = .refreshing
    private(set) var generation = UUID()
    private(set) var projectPaths: [String]

    init() {
        projectPaths = defaults.stringArray(forKey: Self.projectKey) ?? []
    }

    var projectNames: [String] {
        DashboardFormat.projectFolderLabels(projectPaths)
    }

    func setVisible(_ visible: Bool) {
        guard isVisible != visible else { return }
        isVisible = visible
        restartMonitoring()
    }

    func setAwake(_ awake: Bool) {
        guard isAwake != awake else { return }
        isAwake = awake
        restartMonitoring()
    }

    private func restartMonitoring() {
        freshnessWatch?.cancel()
        monitoringState = isVisible && isAwake ? .refreshing : .paused
        generation = UUID()
    }

    func monitor(_ token: UUID, language: AppLanguage) async {
        guard (isVisible || reading == nil), isAwake, generation == token, !Task.isCancelled else { return }

        await service.reset(for: token)
        while !Task.isCancelled, generation == token {
            let start = ContinuousClock.now
            let eligibleApps = NativeCloseDriver.availableApplicationPIDs()
            if let sample = await service.read(
                projectPaths: projectPaths, quittableApplications: eligibleApps, for: token, language: language
            ),
               generation == token, !Task.isCancelled {
                reading = sample
                readingLanguage = language
                monitoringState = isVisible ? .live : .paused
                if isVisible { watchFreshness(for: token) }
            }
            guard isVisible else { break }
            let next = start.advanced(by: .seconds(RecommendationEngine.sampleInterval))
            do {
                try await Task.sleep(until: next, tolerance: .milliseconds(100), clock: .continuous)
            } catch {
                break
            }
        }
    }

    private func watchFreshness(for token: UUID) {
        freshnessWatch?.cancel()
        freshnessWatch = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(RecommendationEngine.maximumSampleGap))
            } catch {
                return
            }
            guard let self, self.generation == token, self.monitoringState == .live else { return }
            self.monitoringState = .refreshing
        }
    }

    func closeGroups(
        _ confirmed: [CloseRequest], onResult: @escaping @MainActor @Sendable (CloseResult) -> Void, language: AppLanguage
    ) async -> [CloseResult] {
        guard !closingGroups else {
            return confirmed.map { CloseResult(request: $0, outcome: .rejected) }
        }
        guard monitoringState == .live, readingLanguage == language else {
            return confirmed.map { CloseResult(request: $0, outcome: .unavailable) }
        }
        closingGroups = true
        defer { closingGroups = false }
        let driver = closeDriver
        let current: @Sendable () async -> [CloseRequest]? = { [weak self] in
            await self?.freshCloseRequests(language: language)
        }
        return await CloseBatch.execute(confirmed, current: current, onResult: { result in
            await onResult(result)
        }) { request in
            await driver.close(request.target) {
                CloseBatch.validationFailure(for: request, current: await current())
            }
        }
    }

    private func freshCloseRequests(language: AppLanguage) async -> [CloseRequest]? {
        let token = generation
        guard isAwake, monitoringState == .live, reading?.processList.status == .complete, !Task.isCancelled else { return nil }
        let request = await service.freshCloseRequests(
            projectPaths: projectPaths, quittableApplications: NativeCloseDriver.availableApplicationPIDs(), language: language
        )
        return generation == token && monitoringState == .live && reading?.processList.status == .complete && isAwake && !Task.isCancelled ? request : nil
    }

    func checkPending(_ target: CloseTarget) async -> CloseOutcome {
        await closeDriver.checkPending(target)
    }

    func addProject(language: AppLanguage) {
        let picker = NSOpenPanel()
        picker.title = language.text("Proje klasörü seçin", "Choose a project folder")
        picker.message = language.text(
            "Klasör yolu yalnızca bu Mac’te saklanır ve süreçleri projeyle eşleştirmek için kullanılır",
            "RAM Brief stores this folder path on this Mac to match processes to the project."
        )
        picker.prompt = language.text("Ekle", "Add")
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = false
        picker.canCreateDirectories = false
        picker.resolvesAliases = true
        guard let window = NSApp.keyWindow else { return }
        picker.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let selected = picker.url, let self else { return }
            let path = selected.standardizedFileURL.resolvingSymlinksInPath().path
            guard path != "/", !self.projectPaths.contains(path) else { return }
            self.projectPaths.append(path)
            self.defaults.set(self.projectPaths, forKey: Self.projectKey)
        }
    }

    func removeProject(at index: Int) {
        guard projectPaths.indices.contains(index) else { return }
        projectPaths.remove(at: index)
        defaults.set(projectPaths, forKey: Self.projectKey)
    }
}

private struct MonitorWindow: View {
    @State private var model = MonitorModel()
    @Environment(\.appLanguage) private var language

    var body: some View {
        let task = MonitorTaskID(generation: model.generation, language: language)
        let state = model.monitoringState == .live && model.readingLanguage != language
            ? .refreshing : model.monitoringState
        Dashboard(
            reading: model.reading, projectNames: model.projectNames,
            addProject: { model.addProject(language: language) }, removeProject: model.removeProject(at:),
            monitoringState: state,
            closeGroups: { confirmed, onResult in await model.closeGroups(confirmed, onResult: onResult, language: language) },
            checkPending: model.checkPending
        )
        .frame(minWidth: 740, minHeight: 520)
        .background(WindowObservation(onVisibility: model.setVisible))
        .task(id: task) { await model.monitor(task.generation, language: task.language) }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
            model.setAwake(false)
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            model.setAwake(true)
        }
    }
}

private struct MonitorTaskID: Equatable {
    let generation: UUID
    let language: AppLanguage
}

private struct WindowObservation: NSViewRepresentable {
    var onVisibility: (Bool) -> Void

    func makeNSView(context: Context) -> VisibilityView {
        let view = VisibilityView()
        view.onVisibility = onVisibility
        return view
    }

    func updateNSView(_ view: VisibilityView, context: Context) {
        view.onVisibility = onVisibility
    }

    final class VisibilityView: NSView {
        var onVisibility: ((Bool) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            guard let window else { return }

            for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                         NSWindow.didDeminiaturizeNotification, NSWindow.didBecomeKeyNotification] {
                center.addObserver(self, selector: #selector(reportVisibility), name: name, object: window)
            }
            for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
                center.addObserver(self, selector: #selector(reportVisibility), name: name, object: NSApp)
            }
            center.addObserver(self, selector: #selector(windowClosing), name: NSWindow.willCloseNotification, object: window)
            Task { @MainActor [weak self] in self?.reportVisibility() }
        }

        @objc private func reportVisibility() {
            let visible = window.map { $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible) } ?? false
            onVisibility?(visible && !NSApp.isHidden)
        }

        @objc private func windowClosing() {
            onVisibility?(false)
        }
    }
}
