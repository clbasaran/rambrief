import BellekCore
import SwiftUI

@MainActor
@Observable
final class CloseReview: Identifiable {
    nonisolated let id = UUID()
    let created = Date()
    var unresolved: Int { results.values.count { $0.outcome.isPending || $0.outcome.needsStatusCheck } }
    var activeCount: Int { requests.count { $0.action == .keepOpen } }

    func excludeMissing(_ available: Set<CloseTarget>) {
        guard stage == .review, requests.contains(where: { !available.contains($0.id) }) else { return }
        plan.excludeMissing(available: available)
    }

    enum Stage { case review, submitting, completed }

    private(set) var plan: CloseReviewPlan
    private(set) var stage = Stage.review
    private(set) var results: [CloseTarget: CloseResult] = [:]
    private(set) var checkedAt: [CloseTarget: Date] = [:]
    private(set) var baseline: ComparisonSample?
    private(set) var followUp: ComparisonSample?
    private var completedAt: Date?

    var requests: [CloseRequest] { plan.requests }
    var hasClosedTargets: Bool { results.values.contains { $0.outcome == .closed } }

    init(plan: CloseReviewPlan) {
        self.plan = plan
    }

    func remove(_ target: CloseTarget) {
        guard stage == .review else { return }
        plan.remove(target)
    }

    func begin() -> Bool {
        guard stage == .review, !requests.isEmpty else { return false }
        stage = .submitting
        return true
    }

    func setBaseline(_ reading: MonitorReading?) {
        baseline = reading.flatMap(ComparisonSample.init)
    }

    func recordProgress(_ result: CloseResult) {
        guard stage == .submitting, requests.contains(where: { $0.id == result.id }) else { return }
        results[result.id] = result
    }

    func complete(_ finalResults: [CloseResult]) {
        for result in finalResults { recordProgress(result) }
        for request in requests where results[request.id] == nil {
            results[request.id] = CloseResult(request: request, outcome: .failed)
        }
        completedAt = .now
        stage = .completed
    }

    func reconcile(_ result: CloseResult) {
        guard stage == .completed, let old = results[result.id]?.outcome, old.isPending || old.needsStatusCheck else { return }
        results[result.id] = result
        checkedAt[result.id] = .now
        if result.outcome == .closed {
            followUp = nil
            completedAt = .now
        }
    }

    func recordFollowUp(_ reading: MonitorReading) {
        guard stage == .completed, hasClosedTargets, followUp == nil,
              let completedAt, reading.date > completedAt else { return }
        followUp = ComparisonSample(reading)
    }
}

@MainActor
struct ReviewHistory {
    private(set) var reviews: [CloseReview] = []

    mutating func add(_ review: CloseReview) {
        reviews.removeAll { $0.id == review.id }
        reviews.insert(review, at: 0)
        var finalized = 0
        reviews.removeAll {
            if $0.unresolved > 0 { return false }
            finalized += 1
            return finalized > 10
        }
    }
}

struct ComparisonSample {
    let pressure: MemoryPressure
    let usedRAM: UInt64

    init?(_ reading: MonitorReading) {
        guard let pressure = reading.pressure, let memory = reading.memoryDetails else { return nil }
        self.pressure = pressure
        usedRAM = memory.usedEstimate
    }

    func pressureText(in language: AppLanguage) -> String {
        switch pressure {
        case .normal: return language.text("Normal", "Normal")
        case .warning: return language.text("Yüksek", "High")
        case .critical: return language.text("Kritik", "Critical")
        }
    }
}

private enum CloseMode {
    case closing, stopping, mixed

    init(_ requests: [CloseRequest]) {
        if requests.contains(where: { $0.target.isProcess }) {
            self = requests.allSatisfy { $0.target.isProcess } ? .stopping : .mixed
        } else {
            self = .closing
        }
    }

    func confirmationTitle(count: Int, in language: AppLanguage) -> String {
        switch self {
        case .closing: return language.text("Kapatmayı onayla", "Confirm close")
        case .stopping: return count == 1 ? language.text("Süreci durdur", "Stop process")
            : language.text("Süreçleri durdur", "Stop processes")
        case .mixed: return language.text("Kapat ve durdur", "Close and stop")
        }
    }
}

struct CloseReviewSheet: View {
    let review: CloseReview
    let canSubmit: Bool
    let eligibleForRetry: Set<CloseTarget>
    let palette: ConsolePalette
    let submit: ([CloseRequest], @escaping @MainActor @Sendable (CloseResult) -> Void) async -> [CloseResult]
    let remove: (CloseTarget) -> Void
    let retry: (Set<CloseTarget>) -> Void
    let checkStatus: (CloseTarget) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.appLanguage) private var language
    @AccessibilityFocusState private var headingFocused: Bool

    private var mode: CloseMode { CloseMode(review.requests) }
    private var sending: Bool { review.stage == .submitting }

    private var retryTargets: Set<CloseTarget> {
        guard canSubmit else { return [] }
        return Set(review.results.values.filter { $0.outcome.canRetry }.map(\.id)).intersection(eligibleForRetry)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            header
            ViewThatFits(in: .vertical) {
                targetList.fixedSize(horizontal: false, vertical: true)
                ScrollView { targetList }
            }
            .frame(maxHeight: review.stage == .completed && review.hasClosedTargets ? 270 : 340)
            if review.stage == .completed, review.hasClosedTargets {
                comparison
            }
            footer
        }
        .padding(23)
        .frame(width: 550)
        .background(palette.paper)
        .foregroundStyle(palette.ink)
        .interactiveDismissDisabled(sending)
        .onChange(of: review.stage) { _, stage in
            if stage == .completed { headingFocused = true }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 21, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($headingFocused)
            if review.stage == .review {
                Text(language.text("Etkin iş bulunan hedefler: \(review.activeCount) · Listeden düşenler: \(review.plan.missing.count)",
                                   "Active targets: \(review.activeCount) · No longer available: \(review.plan.missing.count)"))
                    .font(DashboardType.annotation)
            }
            Text(summary)
                .font(DashboardType.body)
                .foregroundStyle(palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var title: String {
        switch (review.stage, mode) {
        case (.review, .closing): return language.text("Kapatılacak hedefleri gözden geçirin", "Review targets to close")
        case (.review, .stopping): return language.text("Durdurulacak süreçleri gözden geçirin", "Review processes to stop")
        case (.review, .mixed): return language.text("Kapatılacak ve durdurulacak hedefleri gözden geçirin", "Review targets to close or stop")
        case (.submitting, .closing): return language.text("Kapatma sonuçları bekleniyor", "Waiting for close results")
        case (.submitting, .stopping): return language.text("Durdurma sonuçları bekleniyor", "Waiting for stop results")
        case (.submitting, .mixed): return language.text("İşlem sonuçları bekleniyor", "Waiting for results")
        case (.completed, .closing): return language.text("Kapatma sonuçları", "Close results")
        case (.completed, .stopping): return language.text("Durdurma sonuçları", "Stop results")
        case (.completed, .mixed): return language.text("İşlem sonuçları", "Results")
        }
    }

    private var summary: String {
        let count = review.requests.count
        let targetCount = language.text("\(count) hedef", count == 1 ? "1 target" : "\(count) targets")
        switch review.stage {
        case .review:
            guard count > 0 else { return language.text("Onaylanacak hedef kalmadı", "No targets left to confirm") }
            let selected = language.text("Listede \(targetCount) var. Kaydedilmemiş çalışmalar ve devam eden işler etkilenebilir.",
                                         "You selected \(targetCount). Unsaved work and running tasks may be affected.")
            let signal = language.text("Python süreçlerine SIGTERM gönderilir. Kayıt uyarısı görünmeyebilir.",
                                       "Python processes receive SIGTERM. A save prompt may not appear.")
            return mode == .closing ? selected : selected + "\n" + signal
        case .submitting:
            let finished = review.results.count
            return language.text("\(finished)/\(count) hedefin sonucu alındı", "Results received for \(finished) of \(targetCount)")
        case .completed:
            let pending = review.unresolved
            guard pending > 0 else { return targetCount }
            let pendingCount = pending == 1 ? "1 result pending" : "\(pending) results pending"
            return language.text("\(targetCount), \(pending) sonuç bekleniyor", "\(targetCount), \(pendingCount)")
        }
    }

    private var targetList: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !review.requests.isEmpty {
                DashboardRule(palette: palette)
                if review.stage == .review && !review.plan.outsideScope.isEmpty {
                    let visible = review.requests.filter { !review.plan.outsideScope.contains($0.id) }
                    if !visible.isEmpty {
                        section(language.text("Geçerli görünümde", "In current view"), requests: visible)
                    }
                    section(language.text("Görünüm dışında", "Outside current view"),
                            requests: review.requests.filter { review.plan.outsideScope.contains($0.id) })
                } else {
                    rows(review.requests)
                }
            }
        }
    }

    private func section(_ title: String, requests: [CloseRequest]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(DashboardType.annotation.weight(.semibold))
                .foregroundStyle(palette.secondary)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 9)
            rows(requests)
        }
    }

    private func rows(_ requests: [CloseRequest]) -> some View {
        ForEach(requests) { request in
            HStack(alignment: .center, spacing: 12) {
                targetRow(request)
                if review.stage == .review {
                    let targetLabel = [request.name, request.context].compactMap { $0 }.joined(separator: ", ")
                    Button(language.text("Çıkar", "Remove")) { remove(request.id) }
                        .accessibilityLabel(language.text("Seçimden çıkar \(targetLabel)", "Remove \(targetLabel) from selection"))
                }
            }
            .padding(.vertical, 9)
            DashboardRule(palette: palette)
        }
    }

    private func targetRow(_ request: CloseRequest) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(request.name)
                    .font(DashboardType.workTitle)
                if mode == .mixed, review.stage == .review {
                    Spacer()
                    Text(request.target.isProcess ? language.text("Durdur", "Stop") : language.text("Kapat", "Close"))
                        .font(DashboardType.annotation)
                        .foregroundStyle(palette.secondary)
                }
            }
            if let group = request.displayGroup {
                Text(language.text("\(group) grubu, \(request.name) uygulamasının tamamı",
                                   "\(group) group, entire \(request.name) application"))
                    .font(DashboardType.annotation)
                    .foregroundStyle(palette.secondary)
            }
            if let context = request.context {
                Text(context)
                    .font(DashboardType.annotation)
                    .foregroundStyle(palette.secondary)
            }
            if review.stage == .review {
                if let caution = request.caution {
                    Label(caution, systemImage: "exclamationmark.triangle")
                        .font(DashboardType.body)
                        .foregroundStyle(palette.decision)
                }
            } else if let result = review.results[request.id] {
                Label(result.outcome.title(for: request.target, in: language), systemImage: result.outcome.symbol)
                    .font(DashboardType.body.weight(.semibold))
                    .foregroundStyle(result.outcome.needsAttention ? palette.decision : palette.ink)
                if result.outcome.needsStatusCheck {
                    HStack {
                        Button(language.text("Durumu kontrol et", "Check status")) { checkStatus(request.id) }
                        if let time = review.checkedAt[request.id] {
                            Text(time.formatted(date: .omitted, time: .standard))
                                .font(DashboardType.annotation)
                        }
                    }
                }
                if let detail = result.detail(in: language) {
                    Text(detail)
                        .font(DashboardType.annotation)
                        .foregroundStyle(palette.secondary)
                }
            } else {
                Text(language.text("Sonuç bekleniyor", "Waiting for result"))
                    .font(DashboardType.annotation)
                    .foregroundStyle(palette.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var comparison: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(language.text("İşlem sonrası ölçüm", "Measurement after the action"))
                .font(DashboardType.section)
                .accessibilityAddTraits(.isHeader)
            if let after = review.followUp {
                if let before = review.baseline {
                    let delta = Int64(clamping: after.usedRAM) - Int64(clamping: before.usedRAM)
                    let beforeLevel = before.pressureText(in: language)
                    let afterLevel = after.pressureText(in: language)
                    let change = DashboardFormat.delta(delta, language: language)
                    Text(language.text("Bellek baskısı \(beforeLevel) → \(afterLevel), sistem RAM farkı \(change)",
                                       "Memory pressure \(beforeLevel) → \(afterLevel), system RAM change \(change)"))
                        .accessibilityLabel(language.text("Bellek baskısı önce \(beforeLevel), sonra \(afterLevel). Sistem RAM farkı \(change)",
                                                          "Memory pressure changed from \(beforeLevel) to \(afterLevel). System RAM change \(change)"))
                    Text(language.text("Diğer sistem işleri de ölçümü etkileyebilir.", "Other system activity can affect this measurement."))
                } else {
                    let level = after.pressureText(in: language)
                    let used = DashboardFormat.memory(after.usedRAM, language: language) ?? language.text("ölçülemedi", "unavailable")
                    Text(language.text("Bellek baskısı \(level), kullanılan RAM \(used)", "Memory pressure \(level), RAM used \(used)"))
                    Text(language.text("İşlem öncesi bellek ölçümü eksik", "No memory sample from before the action"))
                }
            } else {
                Text(language.text("Sonraki tam bellek ölçümü bekleniyor", "Waiting for the next complete memory sample"))
            }
        }
        .font(DashboardType.annotation)
        .foregroundStyle(palette.secondary)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            switch review.stage {
            case .review:
                if !canSubmit {
                    Text(language.text("Güncel ve tam süreç ölçümü bekleniyor", "Waiting for a current, complete process sample"))
                        .foregroundStyle(palette.secondary)
                }
                Spacer()
                Button(language.text("Vazgeç", "Cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(mode.confirmationTitle(count: review.requests.count, in: language), role: .destructive, action: send)
                    .disabled(!canSubmit || review.requests.isEmpty)
            case .submitting:
                ProgressView(value: Double(review.results.count), total: Double(review.requests.count))
                    .accessibilityLabel(title)
            case .completed:
                let eligible = retryTargets
                if !eligible.isEmpty {
                    let count = eligible.count
                    Button(language.text("\(count) hedefi yeniden seç", count == 1 ? "Reselect 1 target" : "Reselect \(count) targets")) { retry(eligible) }
                        .help(language.text("Hedefleri seçer. Yeni işlem için tekrar onay gerekir.",
                                            "Selects the targets for another review. Confirm the new action to proceed."))
                }
                Spacer()
                Button(language.text("Tamam", "Done")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .font(DashboardType.body)
    }

    private func send() {
        guard canSubmit, review.begin() else { return }
        Task {
            let results = await submit(review.requests) { result in
                review.recordProgress(result)
            }
            review.complete(results)
        }
    }
}

private extension CloseOutcome {
    func title(for target: CloseTarget, in language: AppLanguage) -> String {
        guard target.isProcess else { return title(in: language) }
        switch self {
        case .closed: return language.text("Durdu", "Stopped")
        case .alreadyClosed: return language.text("Zaten durmuş", "Already stopped")
        case .failed: return language.text("Durdurma tamamlanmadı", "Could not stop process")
        case .identityChanged: return language.text("Süreç kimliği değişti", "Process identity changed")
        default: return title(in: language)
        }
    }

    var needsAttention: Bool { self != .closed && self != .alreadyClosed }

    var symbol: String {
        switch self {
        case .closed, .alreadyClosed: return "checkmark.circle"
        case .pending, .processPending, .simulatorTimedOut, .simulatorStillBooted: return "clock"
        case .identityChanged, .activityChanged: return "arrow.triangle.2.circlepath"
        case .unavailable, .rejected, .failed, .stillRunning: return "exclamationmark.circle"
        }
    }
}
