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

    public var title: String {
        switch self {
        case .closed: "Kapandı"
        case .alreadyClosed: "Zaten kapalı"
        case .identityChanged: "Oturum değişti"
        case .unavailable: "Hedef doğrulanamadı"
        case .rejected: "İstek gönderilemedi"
        case .pending: "Kapanış bekleniyor"
        case .processPending: "Durdurma bekleniyor"
        case .failed: "Kapatma tamamlanmadı"
        case .activityChanged: "İş durumu değişti"
        case .stillRunning: "Hedef hâlâ çalışıyor"
        }
    }

    public var detail: String? {
        switch self {
        case .closed, .alreadyClosed: nil
        case .identityChanged: "Listeden yeni oturumu seçip yeniden onaylayın"
        case .unavailable: "Güncel ölçümden sonra hedefi yeniden seçin"
        case .rejected: "macOS kapatma isteğini kabul etmedi"
        case .pending: "Kapanış henüz doğrulanmadı"
        case .processPending: "Durdurma isteği gönderildi. Süreç henüz sonlanmadı."
        case .failed: "Hedefin durumunu kontrol edip yeniden deneyebilirsiniz"
        case .activityChanged: "Son gözlem değişti. Güncel gerekçeyi okuyup yeniden onaylayın."
        case .stillRunning: "Hedefin durumunu inceleyip yeniden onaylayabilirsiniz"
        }
    }
}

public struct CloseResult: Identifiable, Sendable {
    public var id: CloseTarget { request.target }
    public let request: CloseRequest
    public let outcome: CloseOutcome

    public var detail: String? {
        if outcome == .pending {
            return request.target.isSimulator
                ? "Simülatör oturumunun kapanması bekleniyor"
                : "Uygulamanın kayıt veya onay penceresini kontrol edin"
        }
        return outcome.detail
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
