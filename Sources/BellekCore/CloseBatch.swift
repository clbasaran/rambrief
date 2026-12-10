import Foundation

public enum CloseTarget: Hashable, Sendable {
    case application(pid: Int32, startedAt: Date)
    case process(pid: Int32, startedAt: Date, executable: String)
    case simulator(id: UUID, launcherPID: Int32, startedAt: Date, deviceSetPath: String)

    public var isSimulator: Bool {
        if case .simulator = self { return true }
        return false
    }

    public var isProcess: Bool {
        if case .process = self { return true }
        return false
    }

    public static func isPythonExecutable(_ executable: String) -> Bool {
        guard executable.hasPrefix("/"), !executable.contains("\0") else { return false }
        let name = (executable as NSString).lastPathComponent.lowercased()
        if name == "python" || name == "pythonw" { return true }
        guard name.hasPrefix("python") else { return false }
        var version = name.dropFirst("python".count)
        if version.last == "t" { version = version.dropLast() }
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        return (1...3).contains(parts.count) && parts.allSatisfy {
            !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) }
        }
    }

    fileprivate func sharesIdentitySlot(with other: Self) -> Bool {
        switch (self, other) {
        case let (.application(pid, _), .application(otherPID, _)),
             let (.process(pid, _, _), .process(otherPID, _, _)):
            return pid == otherPID
        case let (.simulator(id, _, _, path), .simulator(otherID, _, _, otherPath)):
            return id == otherID && path == otherPath
        default:
            return false
        }
    }
}

public struct CloseRequest: Identifiable, Hashable, Sendable {
    public var id: CloseTarget { target }
    public let target: CloseTarget
    public let name: String
    public let displayGroup: String?
    public let context: String?
    public let caution: String?
    fileprivate let cautionIdentity: String?

    public init(
        target: CloseTarget, name: String, context: String? = nil, caution: String? = nil,
        cautionIdentity: String? = nil, displayGroup: String? = nil
    ) {
        self.target = target
        self.name = name
        self.displayGroup = displayGroup
        self.context = context
        self.caution = caution
        self.cautionIdentity = cautionIdentity ?? caution
    }
}

public enum CloseOutcome: String, Sendable {
    case closed, alreadyClosed, identityChanged, unavailable, rejected, pending, processPending, failed, activityChanged
    case stillRunning

    public var isPending: Bool { self == .pending || self == .processPending }

    public var canRetry: Bool {
        switch self {
        case .unavailable, .rejected, .failed, .activityChanged, .stillRunning: true
        default: false
        }
    }

    public var title: String { title(in: AppLanguage.current) }

    public func title(in language: AppLanguage) -> String {
        switch self {
        case .closed: language.text("Kapandı", "Closed")
        case .alreadyClosed: language.text("Zaten kapalı", "Already closed")
        case .identityChanged: language.text("Oturum değişti", "Session changed")
        case .unavailable: language.text("Hedef doğrulanamadı", "Could not verify target")
        case .rejected: language.text("İstek gönderilemedi", "Could not send request")
        case .pending: language.text("Kapanış bekleniyor", "Waiting for closure")
        case .processPending: language.text("Durdurma bekleniyor", "Waiting for process to stop")
        case .failed: language.text("Kapatma tamamlanmadı", "Could not close target")
        case .activityChanged: language.text("İş durumu değişti", "Activity changed")
        case .stillRunning: language.text("Hedef hâlâ çalışıyor", "Target is still running")
        }
    }

    public var detail: String? { detail(in: AppLanguage.current) }

    public func detail(in language: AppLanguage) -> String? {
        switch self {
        case .closed, .alreadyClosed: nil
        case .identityChanged: language.text("Listeden yeni oturumu seçip yeniden onaylayın", "Select the new session and confirm again")
        case .unavailable: language.text("Güncel ölçümden sonra hedefi yeniden seçin", "Select the target again after the next reading")
        case .rejected: language.text("macOS kapatma isteğini kabul etmedi", "macOS rejected the close request")
        case .pending: language.text("Kapanış henüz doğrulanmadı", "Closure is still unconfirmed")
        case .processPending: language.text("Durdurma isteği gönderildi. Süreç henüz sonlanmadı.", "The stop request was sent. The process is still running.")
        case .failed: language.text("Hedefin durumunu kontrol edip yeniden deneyebilirsiniz", "Check the target’s status and try again")
        case .activityChanged: language.text("Son gözlem değişti. Güncel gerekçeyi okuyup yeniden onaylayın.", "Activity changed. Review the latest reason and confirm again.")
        case .stillRunning: language.text("Hedefin durumunu inceleyip yeniden onaylayabilirsiniz", "Review the target’s status before confirming again")
        }
    }
}

public struct CloseResult: Identifiable, Sendable {
    public var id: CloseTarget { request.target }
    public let request: CloseRequest
    public let outcome: CloseOutcome

    public var detail: String? { detail(in: AppLanguage.current) }

    public func detail(in language: AppLanguage) -> String? {
        if outcome == .pending {
            return request.target.isSimulator
                ? language.text("Simülatör oturumunun kapanması bekleniyor", "Waiting for the simulator session to close")
                : language.text("Uygulamanın kayıt veya onay penceresini kontrol edin", "Check the app for a save or confirmation dialog")
        }
        return outcome.detail(in: language)
    }

    public init(request: CloseRequest, outcome: CloseOutcome) {
        self.request = request
        self.outcome = outcome
    }
}

public enum CloseBatch {
    public static func validationFailure(for request: CloseRequest, current: [CloseRequest]?) -> CloseOutcome? {
        guard let current else { return .unavailable }
        guard let live = current.first(where: { $0.target == request.target }) else {
            return current.contains { request.target.sharesIdentitySlot(with: $0.target) }
                ? .identityChanged : .unavailable
        }
        guard live.name == request.name, live.displayGroup == request.displayGroup else { return .identityChanged }
        if let caution = live.cautionIdentity, !caution.isEmpty, caution != request.cautionIdentity {
            return .activityChanged
        }
        return nil
    }

    public static func execute(
        _ confirmed: [CloseRequest],
        current: @escaping @Sendable () async -> [CloseRequest]?,
        onResult: @escaping @Sendable (CloseResult) async -> Void = { _ in },
        using close: @escaping @Sendable (CloseRequest) async -> CloseOutcome
    ) async -> [CloseResult] {
        var included: Set<CloseTarget> = []
        let plan = confirmed.filter { included.insert($0.target).inserted }
        var results = [CloseResult?](repeating: nil, count: plan.count)

        await withTaskGroup(of: (Int, CloseResult).self) { tasks in
            var next = plan.enumerated().makeIterator()
            for _ in 0..<min(4, plan.count) {
                if let entry = next.next() {
                    tasks.addTask { await perform(entry, current: current, using: close) }
                }
            }
            while let (index, result) = await tasks.next() {
                results[index] = result
                await onResult(result)
                if let entry = next.next() {
                    tasks.addTask { await perform(entry, current: current, using: close) }
                }
            }
        }
        return results.compactMap { $0 }
    }

    private static func perform(
        _ entry: (Int, CloseRequest), current: @Sendable () async -> [CloseRequest]?,
        using close: @Sendable (CloseRequest) async -> CloseOutcome
    ) async -> (Int, CloseResult) {
        let (index, request) = entry
        let live = Task.isCancelled ? nil : await current()
        let outcome: CloseOutcome
        if Task.isCancelled {
            outcome = .unavailable
        } else if let failure = validationFailure(for: request, current: live) {
            outcome = failure
        } else {
            outcome = await close(request)
        }
        return (index, CloseResult(request: request, outcome: outcome))
    }
}
