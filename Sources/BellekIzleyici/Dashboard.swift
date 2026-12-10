import BellekCore
import SwiftUI

struct Dashboard: View {
    let reading: MonitorReading?
    let projectNames: [String]
    let addProject: () -> Void
    let removeProject: (Int) -> Void
    var monitoringState: MonitoringState = .live
    var closeGroups: (([CloseRequest], @escaping @MainActor @Sendable (CloseResult) -> Void) async -> [CloseResult])? = nil
    var checkPending: ((CloseTarget) async -> CloseOutcome)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool
    @State private var query = ""
    @State private var order: GroupOrder = .memory
    @State private var scope: DecisionScope = .all
    @State private var expanded = Set<String>()
    @State private var selection: String?
    @State private var rankedIDs: [String] = []
    @State private var awayFromTop = false
    @State private var focusedGroup: String?
    @State private var selectedForClosure: [CloseTarget: CloseRequest] = [:]
    @State private var closeReview: CloseReview?
    @State private var lastCloseReview: CloseReview?
    @State private var closeRunning = false
    @State private var pendingClose: [CloseTarget: PendingClosure] = [:]
    @State private var showUnavailable = false

    private var palette: ConsolePalette { ConsolePalette(dark: colorScheme == .dark) }
    private var live: Bool { monitoringState == .live }
    private var currentProcessList: Bool { live && reading?.processList.status == .complete }

    var body: some View {
        let sorted = visibleGroups
        let sortedIDs = sorted.map(\.id)
        let groupIDs = Set(sortedIDs)
        let holdingOrder = preservingOrder(in: sorted, ids: groupIDs)
        let displayed = holdingOrder ? preservedOrder(for: sorted) : sorted
        return VStack(spacing: 0) {
            PressureOverview(reading: reading, monitoringState: monitoringState, palette: palette)
                .padding(.horizontal, DashboardLayout.gutter)
                .padding(.top, 13)
                .padding(.bottom, 10)
                .frame(maxWidth: DashboardLayout.maximumWidth)
                .frame(maxWidth: .infinity)

            controls

            workList(
                displayed, sortedIDs: sortedIDs, groupIDs: groupIDs, holdingOrder: holdingOrder,
                orderIsDeferred: displayed.map(\.id) != sortedIDs
            )

            inventoryNotice

            if closeGroups != nil {
                closeControls
            }
        }
        .background(palette.paper)
        .foregroundStyle(palette.ink)
        .environment(\.locale, DashboardFormat.locale)
        .frame(minWidth: 740, minHeight: 500)
        .focusedSceneValue(\.dashboardSearch) { searchFocused = true }
        .sheet(item: $closeReview) { review in
            CloseReviewSheet(
                review: review, canSubmit: currentProcessList, eligibleForRetry: Set(availableCloseRequests.map(\.id)),
                palette: palette, submit: submitClose, remove: removeFromReview, retry: prepareRetry
            )
        }
        .task(id: PendingCheckKey(active: live && !closeRunning, targets: Set(pendingClose.keys))) {
            await watchPendingClosures()
        }
        .onChange(of: reading?.date) { _, _ in
            guard currentProcessList, let reading else { return }
            lastCloseReview?.recordFollowUp(reading)
        }
    }

    private var availableCloseRequests: [CloseRequest] {
        (reading?.groups ?? []).compactMap(\.closeRequest).filter { pendingClose[$0.id] == nil }
    }

    private var matchingCloseRequests: [CloseRequest] {
        visibleGroups.compactMap(\.closeRequest).filter { pendingClose[$0.id] == nil }
    }

    private var canSelectForClosure: Bool {
        currentProcessList && !closeRunning && closeReview == nil
    }

    private var closeControls: some View {
        let matching = matchingCloseRequests
        let visible = Set(matching.map(\.id))
        let selected = Set(selectedForClosure.keys)
        let hidden = selectedForClosure.keys.count { !visible.contains($0) }
        let canReview = canSelectForClosure && !selectedForClosure.isEmpty
        let skipped = visibleGroups.compactMap(closeUnavailableReason)
        let reasons = skipped.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        return VStack(spacing: 0) {
            DashboardRule(palette: palette)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(selectionSummary(hidden: hidden, available: visible.count))
                        .font(DashboardType.body.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Tümünü seç") {
                        selectedForClosure = CloseReviewPlan.selection(from: matching)
                    }
                    .disabled(!canSelectForClosure || visible.isEmpty || selected == visible)
                    .help("Geçerli arama ve süzgeçle eşleşen tüm uygun hedefleri seç")
                    Button("Seçimi temizle") { selectedForClosure.removeAll() }
                        .disabled(selectedForClosure.isEmpty || closeRunning)
                    Button(action: reviewClosure) {
                        Text("Seçimi gözden geçir")
                            .foregroundStyle(canReview ? palette.actionInk : palette.secondary)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.action)
                    .disabled(!canReview)
                }
                .controlSize(.large)
                if (currentProcessList && !skipped.isEmpty) || lastCloseReview != nil || !pendingClose.isEmpty {
                    HStack(spacing: 8) {
                        if currentProcessList, !skipped.isEmpty {
                            Button("\(skipped.count) satır seçilemez") { showUnavailable.toggle() }
                                .buttonStyle(.link)
                                .popover(isPresented: $showUnavailable, arrowEdge: .bottom) {
                                    unavailableSummary(reasons: reasons)
                                }
                        }
                        if !pendingClose.isEmpty {
                            Text("\(pendingClose.count) hedefin sonucu bekleniyor")
                                .foregroundStyle(palette.secondary)
                        }
                        Spacer(minLength: 0)
                        if let lastCloseReview {
                            Button("Son işlem sonuçları") { closeReview = lastCloseReview }
                                .buttonStyle(.link)
                                .disabled(closeRunning)
                        }
                    }
                }
            }
            .font(DashboardType.annotation)
            .padding(.horizontal, DashboardLayout.gutter)
            .padding(.vertical, 8)
            .frame(maxWidth: DashboardLayout.maximumWidth)
            .frame(maxWidth: .infinity)
        }
        .background(palette.overview)
    }

    private func selectionSummary(hidden: Int, available: Int) -> String {
        if hidden > 0 { return "\(selectedForClosure.count) seçili, \(hidden) tanesi görünüm dışında" }
        if selectedForClosure.isEmpty { return "\(available) uygun hedef" }
        return "\(selectedForClosure.count) seçili"
    }

    private func unavailableSummary(reasons: [String: Int]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Toplu seçime alınmayan satırlar").font(DashboardType.section)
            ViewThatFits(in: .vertical) {
                unavailableReasons(reasons)
                ScrollView { unavailableReasons(reasons) }
            }
            .frame(maxHeight: 230)
        }
        .padding(15)
        .frame(width: 310, alignment: .leading)
    }

    private func unavailableReasons(_ reasons: [String: Int]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(reasons.keys.sorted(), id: \.self) { reason in
                Text("\(reasons[reason] ?? 0) satır — \(reason)")
                    .foregroundStyle(palette.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func closeUnavailableReason(for item: AssessedGroup) -> String? {
        if let request = item.closeRequest {
            return pendingClose[request.id] == nil ? nil : "Önceki işlem bekliyor"
        }
        return item.group.closeUnavailableReason ?? "Bu grup için işlem hedefi doğrulanamadı"
    }

    private func closeControl(for item: AssessedGroup) -> WorkCloseControl? {
        guard closeGroups != nil else { return nil }
        if let reason = closeUnavailableReason(for: item) { return WorkCloseControl(unavailableReason: reason) }
        guard let request = item.closeRequest else { return nil }
        let identity = [request.displayGroup, request.name, request.context].compactMap { $0 }.joined(separator: ", ")
        return WorkCloseControl(selection: Binding(
            get: { selectedForClosure[request.id] != nil },
            set: { selected in
                guard canSelectForClosure else { return }
                selectedForClosure[request.id] = selected ? request : nil
            }
        ), enabled: canSelectForClosure, stopsProcess: request.target.isProcess, identity: identity)
    }

    private func reviewClosure() {
        guard canSelectForClosure, !selectedForClosure.isEmpty else { return }
        closeReview = CloseReview(plan: CloseReviewPlan(
            selected: Array(selectedForClosure.values), current: availableCloseRequests,
            inScope: Set(matchingCloseRequests.map(\.id))
        ))
    }

    private func removeFromReview(_ target: CloseTarget) {
        guard let closeReview, closeReview.stage == .review else { return }
        closeReview.remove(target)
        selectedForClosure.removeValue(forKey: target)
    }

    private func prepareRetry(_ targets: Set<CloseTarget>) {
        guard currentProcessList, !closeRunning else { return }
        let requests = availableCloseRequests.filter { targets.contains($0.id) }
        selectedForClosure = CloseReviewPlan.selection(from: requests)
        closeReview = nil
    }

    private func submitClose(
        _ requests: [CloseRequest], progress: @escaping @MainActor @Sendable (CloseResult) -> Void
    ) async -> [CloseResult] {
        guard currentProcessList, let closeGroups, !closeRunning, let closeReview, closeReview.requests == requests else {
            return requests.map { CloseResult(request: $0, outcome: .unavailable) }
        }
        closeReview.setBaseline(reading)
        closeRunning = true
        defer { closeRunning = false }
        let results = await closeGroups(requests, progress)
        for result in results where result.outcome.isPending {
            pendingClose[result.id] = PendingClosure(result: result, review: closeReview)
        }
        selectedForClosure.removeAll()
        lastCloseReview = closeReview
        return results
    }

    private func watchPendingClosures() async {
        guard live, !closeRunning, let checkPending else { return }
        while !Task.isCancelled, !pendingClose.isEmpty {
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            for pending in Array(pendingClose.values) {
                let previous = pending.result
                let outcome = await checkPending(previous.id)
                guard !Task.isCancelled else { return }
                if !outcome.isPending, pendingClose.removeValue(forKey: previous.id) != nil {
                    pending.review.reconcile(CloseResult(request: previous.request, outcome: outcome))
                }
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text("İş grupları")
                    .font(DashboardType.section)
                    .accessibilityAddTraits(.isHeader)
                    .fixedSize()
                Spacer(minLength: 6)
                searchField
                Menu {
                    Picker("Sırala", selection: $order) {
                        ForEach(GroupOrder.allCases) { choice in
                            Text(choice.label).tag(choice)
                        }
                    }
                } label: {
                    Label(order.label, systemImage: "arrow.down")
                        .fixedSize()
                }
                .accessibilityLabel("Sırala")
                .accessibilityValue(order.label)
                .fixedSize()
                .help("İş gruplarını en yüksek değerden başlayarak sırala")
                projectMenu
            }
            .controlSize(.large)
            .padding(.bottom, 8)
            decisionPicker
                .frame(maxWidth: 700, alignment: .leading)
                .padding(.bottom, 7)
            if order == .growth, live, !visibleGroups.isEmpty,
               !visibleGroups.contains(where: { $0.memoryChange?.basis == .comparable }) {
                Text("RAM değişimi için en az 15 sn kesintisiz ve tam ölçüm gerekiyor")
                    .foregroundStyle(palette.secondary)
                    .padding(.bottom, 6)
            }
        }
        .font(DashboardType.annotation)
        .padding(.horizontal, DashboardLayout.gutter)
        .frame(maxWidth: DashboardLayout.maximumWidth)
        .frame(maxWidth: .infinity)
    }

    private func listHeading(sortedIDs: [String], holdingOrder: Bool, orderIsDeferred: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                processListNotice
                Spacer(minLength: 2)
                if holdingOrder {
                    Label("Sıra sabit", systemImage: "pause")
                        .fixedSize()
                    Button("Sırayı güncelle") { rankedIDs = sortedIDs }
                        .disabled(!orderIsDeferred)
                        .fixedSize()
                }
                HStack(spacing: DashboardLayout.metricGap) {
                    Text("Yaklaşık RAM")
                        .frame(width: DashboardLayout.memoryColumn, alignment: .trailing)
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("CPU")
                        Text("%100 = 1 çekirdek")
                            .font(DashboardType.badge)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .frame(width: DashboardLayout.cpuColumn, alignment: .trailing)
                }
                .font(DashboardType.annotation.weight(.medium))
                .accessibilityHidden(true)
            }
            .foregroundStyle(palette.secondary)
            .padding(.horizontal, DashboardLayout.rowInset)
            .padding(.vertical, 4)
            .frame(minHeight: 35)
            .background(palette.paper)
            DashboardRule(palette: palette)
        }
    }

    private var decisionPicker: some View {
        let measuredGroups = searchedGroups
        return Picker("Öneriye göre süz", selection: $scope) {
            ForEach(DecisionScope.allCases) { choice in
                let count = measuredGroups.count { choice.includes($0) }
                Text(live && reading != nil && choice != .all ? "\(choice.title) (\(count))" : choice.title)
                    .tag(choice)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .disabled(!live || reading == nil)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var processListNotice: some View {
        if let list = reading?.processList {
            let coverage = list.coverage
            let prior = list.groupsSampledAt.map { ", gösterilen liste \(DashboardFormat.time($0)) ölçümünden" } ?? ""
            let message: String = switch list.status {
            case .complete: "\(coverage.total) süreç görüldü, RAM ölçümü \(coverage.ramMeasured)/\(coverage.total)"
            case .partial: "Süreç listesi eksik, \(coverage.total) kayıt okunabildi\(prior)"
            case .unavailable: "Süreç listesi okunamadı\(prior)"
            }
            Label(message, systemImage: list.status == .complete ? "checkmark.circle" : "info.circle")
                .font(DashboardType.annotation)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var inventoryNotice: some View {
        if let status = reading?.simulatorInventoryStatus, status != .current {
            let message: String = switch status {
            case .current: ""
            case .refreshing: "Simülatör envanteri doğrulanıyor"
            case .stale: "Simülatörlerde son doğrulanan envanter gösteriliyor"
            case .unavailable: "Simülatör envanteri okunamadı"
            }
            DashboardRule(palette: palette)
            Label(message, systemImage: "info.circle")
                .font(DashboardType.annotation)
                .foregroundStyle(palette.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, DashboardLayout.gutter)
                .padding(.vertical, 9)
                .frame(maxWidth: DashboardLayout.maximumWidth)
                .frame(maxWidth: .infinity)
        }
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(palette.secondary)
                .accessibilityHidden(true)
            ZStack(alignment: .leading) {
                if query.isEmpty {
                    Text("İş veya proje ara")
                        .foregroundStyle(palette.secondary)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                TextField("", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .accessibilityLabel("İş gruplarında ara")
                    .help("Grup, doğrulanmış proje ve iş adlarında ara")
            }
            if !query.isEmpty {
                Button {
                    query = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(palette.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Aramayı temizle")
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 31)
        .frame(minWidth: 142, idealWidth: 210, maxWidth: 244)
        .background(palette.field, in: RoundedRectangle(cornerRadius: 3))
        .overlay {
            RoundedRectangle(cornerRadius: 3)
                .strokeBorder(searchFocused ? palette.focus : palette.controlRule, lineWidth: searchFocused ? 2 : 1)
                .allowsHitTesting(false)
        }
    }

    private var projectMenu: some View {
        Menu {
            Button("Proje klasörü ekle", systemImage: "plus", action: addProject)
            if !projectNames.isEmpty {
                Divider()
                ForEach(projectNames.indices, id: \.self) { index in
                    Button("\(projectNames[index]) klasörünü kaldır", systemImage: "minus") {
                        removeProject(index)
                    }
                }
            }
        } label: {
            Label("Proje klasörleri", systemImage: "folder.badge.plus")
                .fixedSize()
        }
        .accessibilityLabel("Proje klasörleri")
        .help("İzlenecek proje klasörleri")
        .fixedSize()
    }

    private var searchedGroups: [AssessedGroup] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return (reading?.groups ?? []).filter { matches($0.group, term: term) }
    }

    private var visibleGroups: [AssessedGroup] {
        searchedGroups.filter { scope.includes($0) }.sorted(by: order.precedes)
    }

    private func matches(_ group: GroupObservation, term: String) -> Bool {
        if term.isEmpty { return true }
        let verifiedJobs = group.members.lazy.filter { $0.id.hasPrefix("job:") }.map(\.name)
        var labels = [group.name, group.subtitle ?? ""] + group.projectNames + verifiedJobs
        switch group.closeTarget {
        case let .application(pid, _), let .process(pid, _, _):
            labels.append("PID \(pid)")
        case let .simulator(id, _, _, _):
            labels.append(id.uuidString)
        case nil:
            break
        }
        return labels.contains {
            $0.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], locale: DashboardFormat.locale) != nil
        }
    }

    private func preservingOrder(in groups: [AssessedGroup], ids: Set<String>) -> Bool {
        awayFromTop || !expanded.isDisjoint(with: ids) || focusedGroup.map(ids.contains) == true
            || (!selectedForClosure.isEmpty && groups.contains { item in
                item.closeRequest.map { selectedForClosure[$0.id] != nil } == true
            })
    }

    private func workList(
        _ groups: [AssessedGroup], sortedIDs: [String], groupIDs: Set<String>,
        holdingOrder: Bool, orderIsDeferred: Bool
    ) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Color.clear
                        .frame(height: 0)
                        .id("work-list-top")
                        .accessibilityHidden(true)

                    Section {
                        if groups.isEmpty {
                            emptyState
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        ForEach(groups) { item in
                            VStack(spacing: 0) {
                                WorkRow(
                                    item: item,
                                    sampledAt: reading?.processList.groupsSampledAt,
                                    live: currentProcessList,
                                    expanded: expanded.contains(item.id),
                                    selected: selection == item.id,
                                    palette: palette,
                                    closeControl: closeControl(for: item),
                                    onFocus: { focused in
                                        if focused { focusedGroup = item.id }
                                        else if focusedGroup == item.id { focusedGroup = nil }
                                    }
                                ) {
                                    selection = item.id
                                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                                        if !expanded.insert(item.id).inserted {
                                            expanded.remove(item.id)
                                        }
                                    }
                                }
                                DashboardRule(palette: palette)
                            }
                        }
                    } header: {
                        listHeading(sortedIDs: sortedIDs, holdingOrder: holdingOrder, orderIsDeferred: orderIsDeferred)
                    }
                }
                .padding(.horizontal, DashboardLayout.gutter)
                .frame(maxWidth: DashboardLayout.maximumWidth)
                .frame(maxWidth: .infinity)
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > 2
            } action: { _, away in
                awayFromTop = away
            }
            .onChange(of: sortedIDs, initial: true) { _, ids in
                if !holdingOrder { rankedIDs = ids }
                else {
                    let retained = rankedIDs.filter(groupIDs.contains)
                    let known = Set(retained)
                    rankedIDs = retained + ids.filter { !known.contains($0) }
                }
            }
            .onChange(of: holdingOrder) { _, preserving in
                if !preserving { rankedIDs = sortedIDs }
            }
            .onChange(of: query) { _, _ in resetRanking(sortedIDs, proxy: proxy) }
            .onChange(of: order) { _, _ in resetRanking(sortedIDs, proxy: proxy) }
            .onChange(of: scope) { _, _ in resetRanking(sortedIDs, proxy: proxy) }
            .accessibilityLabel("İş grupları")
        }
    }

    private func preservedOrder(for groups: [AssessedGroup]) -> [AssessedGroup] {
        let byID = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        let frozen = Set(rankedIDs)
        return rankedIDs.compactMap { byID[$0] } + groups.filter { !frozen.contains($0.id) }
    }

    private func resetRanking(_ ids: [String], proxy: ScrollViewProxy) {
        rankedIDs = ids
        proxy.scrollTo("work-list-top", anchor: .top)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(emptyTitle)
                .font(DashboardType.section)
            if reading != nil, scope != .all || !query.isEmpty {
                Button("Süzgeçleri temizle") {
                    scope = .all
                    query = ""
                }
                .buttonStyle(.link)
            }
        }
        .padding(.vertical, 18)
        .foregroundStyle(palette.secondary)
    }

    private var emptyTitle: String {
        if reading == nil { return "İlk süreç ölçümü bekleniyor" }
        if !query.isEmpty { return "Aramayla eşleşen iş grubu bulunamadı" }
        if scope != .all {
            return live ? scope.emptyTitle : "Son ölçümde bu süzgeçle eşleşen iş yok"
        }
        return "İş grubu okunamadı"
    }
}

private struct PendingCheckKey: Hashable {
    let active: Bool
    let targets: Set<CloseTarget>
}

private struct PendingClosure {
    let result: CloseResult
    let review: CloseReview
}

private struct DashboardSearchKey: FocusedValueKey {
    typealias Value = @MainActor () -> Void
}

private extension FocusedValues {
    var dashboardSearch: DashboardSearchKey.Value? {
        get { self[DashboardSearchKey.self] }
        set { self[DashboardSearchKey.self] = newValue }
    }
}

struct DashboardCommands: Commands {
    @FocusedValue(\.dashboardSearch) private var find

    var body: some Commands {
        CommandGroup(after: .textEditing) {
            Button("İş gruplarında ara") { find?() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(find == nil)
        }
    }
}

private enum GroupOrder: CaseIterable, Identifiable {
    case memory, growth, cpu

    var id: Self { self }
    var label: String {
        switch self {
        case .memory: return "RAM’e göre"
        case .growth: return "RAM artışı"
        case .cpu: return "CPU’ya göre"
        }
    }

    func precedes(_ first: AssessedGroup, _ second: AssessedGroup) -> Bool {
        if (first.group.kind == .system) != (second.group.kind == .system) {
            return first.group.kind != .system
        }
        let lhs = value(first)
        let rhs = value(second)
        if lhs != rhs {
            guard let lhs else { return false }
            guard let rhs else { return true }
            return lhs > rhs
        }
        let nameOrder = first.group.name.compare(second.group.name, options: [.caseInsensitive, .numeric], locale: DashboardFormat.locale)
        return nameOrder == .orderedSame ? first.id < second.id : nameOrder == .orderedAscending
    }

    private func value(_ item: AssessedGroup) -> Double? {
        switch self {
        case .memory: return item.group.footprint.map(Double.init)
        case .growth:
            guard let change = item.memoryChange, change.basis == .comparable else { return nil }
            return Double(change.bytes)
        case .cpu: return item.group.cpu
        }
    }
}

private enum DecisionScope: CaseIterable, Identifiable {
    case all, active, closing, uncertain, system

    var id: Self { self }

    var title: String {
        switch self {
        case .all: return "Tümü"
        case .active: return "Etkin işler"
        case .closing: return "Kapatma adayları"
        case .uncertain: return "Yeni veya belirsiz"
        case .system: return "Sistem"
        }
    }

    var emptyTitle: String {
        switch self {
        case .all: return "İş grubu okunamadı"
        case .active: return "Doğrulanmış etkin iş yok"
        case .closing: return "Kapatmayı düşünebileceğiniz grup yok"
        case .uncertain: return "Yeni veya belirsiz iş grubu yok"
        case .system: return "Sistem grubu okunamadı"
        }
    }

    func includes(_ item: AssessedGroup) -> Bool {
        if self == .all { return true }
        if self == .system || item.group.kind == .system {
            return self == .system && item.group.kind == .system
        }
        switch self {
        case .all: return true
        case .active: return item.recommendation.action == .keepOpen
        case .closing: return item.recommendation.action == .considerClosing
        case .uncertain: return item.recommendation.action == .wait || item.recommendation.action == .uncertain
        case .system: return false
        }
    }
}
