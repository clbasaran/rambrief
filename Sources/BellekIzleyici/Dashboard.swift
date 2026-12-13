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
    @Environment(\.appLanguage) private var language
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
    @State private var history = ReviewHistory()
    @State private var closeRunning = false
    @State private var pendingClose: [CloseTarget: PendingClosure] = [:]
    @State private var showUnavailable = false

    private var palette: ConsolePalette { ConsolePalette(dark: colorScheme == .dark) }
    private var live: Bool { monitoringState == .live }
    var currentProcessList: Bool { live && reading?.processList.status == .complete }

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
        .environment(\.locale, language.locale)
        .frame(minWidth: 740, minHeight: 500)
        .focusedSceneValue(\.dashboardSearch) { searchFocused = true }
        .sheet(item: $closeReview) { review in
            CloseReviewSheet(
                review: review, canSubmit: currentProcessList, eligibleForRetry: Set(availableCloseRequests.map(\.id)),
                palette: palette, submit: submitClose, remove: removeFromReview, retry: prepareRetry, checkStatus: checkStatus
            )
        }
        .task(id: PendingCheckKey(active: live && !closeRunning, targets: Set(pendingClose.keys))) {
            await watchPendingClosures()
        }
        .onChange(of: reading?.date) { _, _ in
            guard currentProcessList, let reading else { return }
            closeReview?.excludeMissing(Set(availableCloseRequests.map(\.id)))
            for review in history.reviews { review.recordFollowUp(reading) }
        }
        .onChange(of: language) { _, _ in
            if closeReview?.stage == .review { closeReview = nil }
        }
    }

    private var availableCloseRequests: [CloseRequest] {
        (reading?.groups ?? []).compactMap { $0.closeRequest(in: language) }.filter { pendingClose[$0.id] == nil }
    }

    private var matchingCloseRequests: [CloseRequest] {
        visibleGroups.compactMap { $0.closeRequest(in: language) }.filter { pendingClose[$0.id] == nil }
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
                    Button(language.text("Tümünü seç", "Select all")) {
                        selectedForClosure = CloseReviewPlan.selection(from: matching)
                    }
                    .disabled(!canSelectForClosure || visible.isEmpty || selected == visible)
                    .help(language.text("Geçerli arama ve süzgeçle eşleşen tüm uygun hedefleri seç", "Select all eligible targets in the current search and filter"))
                    Button(language.text("Seçimi temizle", "Clear selection")) { selectedForClosure.removeAll() }
                        .disabled(selectedForClosure.isEmpty || closeRunning)
                    Button(action: reviewClosure) {
                        Text(language.text("Seçimi gözden geçir", "Review selection"))
                            .foregroundStyle(canReview ? palette.actionInk : palette.secondary)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.action)
                    .disabled(!canReview)
                }
                .controlSize(.large)
                if (currentProcessList && !skipped.isEmpty) || !history.reviews.isEmpty || !pendingClose.isEmpty {
                    HStack(spacing: 8) {
                        if currentProcessList, !skipped.isEmpty {
                            Button(language.text("\(skipped.count) satır seçilemez", "Unavailable rows (\(skipped.count))")) { showUnavailable.toggle() }
                                .buttonStyle(.link)
                                .popover(isPresented: $showUnavailable, arrowEdge: .bottom) {
                                    unavailableSummary(reasons: reasons)
                                }
                        }
                        Spacer(minLength: 0)
                        if !history.reviews.isEmpty {
                            Menu(language.text("İşlem geçmişi · \(pendingClose.count) bekleyen", "History · \(pendingClose.count) pending")) {
                                ForEach(history.reviews) { review in
                                    let time = review.created.formatted(date: .omitted, time: .standard)
                                    let name = review.requests.first?.name ?? ""
                                    let status = language.text("\(review.unresolved) bekleyen", "\(review.unresolved) pending")
                                    Button("\(time) · \(name) (\(review.requests.count)) · \(status)") { closeReview = review }
                                }
                            }
                            .fixedSize()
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
        let selected = selectedForClosure.count
        if hidden > 0 {
            return language.text("\(selected) seçili, \(hidden) tanesi görünüm dışında", "\(selected) selected, \(hidden) outside this view")
        }
        if selected == 0 {
            return language.text("\(available) uygun hedef", available == 1 ? "1 eligible target" : "\(available) eligible targets")
        }
        return language.text("\(selected) seçili", "\(selected) selected")
    }

    private func unavailableSummary(reasons: [String: Int]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(language.text("Toplu seçime alınmayan satırlar", "Rows excluded from bulk selection"))
                .font(DashboardType.section)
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
                let count = reasons[reason] ?? 0
                let rows = count == 1 ? "1 row" : "\(count) rows"
                Text(language.text("\(count) satır — \(reason)", "\(rows) — \(reason)"))
                    .foregroundStyle(palette.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func closeUnavailableReason(for item: AssessedGroup) -> String? {
        if let request = item.closeRequest(in: language) {
            return pendingClose[request.id] == nil ? nil : language.text("Önceki işlem bekliyor", "Previous action is still pending")
        }
        return item.group.closeUnavailableReason ?? language.text("Bu grup için işlem hedefi doğrulanamadı", "No verified action target for this group")
    }

    private func closeControl(for item: AssessedGroup) -> WorkCloseControl? {
        guard closeGroups != nil else { return nil }
        if let reason = closeUnavailableReason(for: item) { return WorkCloseControl(unavailableReason: reason) }
        guard let request = item.closeRequest(in: language) else { return nil }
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
        for result in results where result.outcome.isPending || result.outcome.needsStatusCheck {
            pendingClose[result.id] = PendingClosure(result: result, review: closeReview)
        }
        selectedForClosure.removeAll()
        history.add(closeReview)
        return results
    }

    private func watchPendingClosures() async {
        guard live, !closeRunning, let checkPending else { return }
        while !Task.isCancelled {
            let automatic = pendingClose.values.filter { $0.result.outcome.isPending }
            guard !automatic.isEmpty else { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            for pending in automatic {
                guard !Task.isCancelled else { return }
                await refreshStatus(pending, using: checkPending)
            }
        }
    }

    private func checkStatus(_ target: CloseTarget) {
        guard let pending = pendingClose[target], let checkPending else { return }
        Task { await refreshStatus(pending, using: checkPending) }
    }

    private func refreshStatus(_ pending: PendingClosure, using check: (CloseTarget) async -> CloseOutcome) async {
        let previous = pending.result
        let outcome = await check(previous.id)
        guard pendingClose[previous.id]?.review === pending.review, !outcome.isPending else { return }
        let result = CloseResult(request: previous.request, outcome: outcome)
        pendingClose[previous.id] = outcome.needsStatusCheck ? PendingClosure(result: result, review: pending.review) : nil
        pending.review.reconcile(result)
        history.add(pending.review)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text(language.text("İş grupları", "Work groups"))
                    .font(DashboardType.section)
                    .accessibilityAddTraits(.isHeader)
                    .fixedSize()
                Spacer(minLength: 6)
                searchField
                Menu {
                    Picker(language.text("Sırala", "Sort"), selection: $order) {
                        ForEach(GroupOrder.allCases) { choice in
                            Text(choice.label(in: language)).tag(choice)
                        }
                    }
                } label: {
                    Label(order.label(in: language), systemImage: "arrow.down")
                        .fixedSize()
                }
                .accessibilityLabel(language.text("Sırala", "Sort"))
                .accessibilityValue(order.label(in: language))
                .fixedSize()
                .help(language.text("İş gruplarını en yüksek değerden başlayarak sırala", "Sort work groups from highest to lowest"))
                projectMenu
            }
            .controlSize(.large)
            .padding(.bottom, 8)
            decisionPicker
                .frame(maxWidth: 700, alignment: .leading)
                .padding(.bottom, 7)
            if order == .growth, currentProcessList, let notice = GrowthNotice.reason(visibleGroups) {
                Text(notice.text(language))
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
                    Label(language.text("Sıra sabit", "Order held"), systemImage: "pause")
                        .fixedSize()
                    Button(language.text("Sırayı güncelle", "Refresh order")) { rankedIDs = sortedIDs }
                        .disabled(!orderIsDeferred)
                        .fixedSize()
                }
                HStack(spacing: DashboardLayout.metricGap) {
                    Text(language.text("Yaklaşık RAM", "Approx. RAM"))
                        .frame(width: DashboardLayout.memoryColumn, alignment: .trailing)
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("CPU")
                        Text(language.text("%100 = 1 çekirdek", "100% = 1 core"))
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
        return Picker(language.text("Öneriye göre süz", "Filter by recommendation"), selection: currentProcessList ? $scope : .constant(.all)) {
            ForEach(DecisionScope.allCases) { choice in
                let count = measuredGroups.count { choice.includes($0) }
                let title = choice.title(in: language)
                Text(currentProcessList && choice != .all ? "\(title) (\(count))" : title)
                    .tag(choice)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .disabled(!currentProcessList)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var processListNotice: some View {
        if let list = reading?.processList {
            let coverage = list.coverage
            let prior = list.groupsSampledAt.map {
                let time = DashboardFormat.time($0, language: language)
                return language.text(", gösterilen liste \(time) ölçümünden", ", showing the list sampled at \(time)")
            } ?? ""
            let total = coverage.total
            let processes = total == 1 ? "1 process" : "\(total) processes"
            let message: String = switch list.status {
            case .complete:
                language.text("\(total) süreç görüldü, RAM ölçümü \(coverage.ramMeasured)/\(total)",
                              "\(processes) found, RAM measured for \(coverage.ramMeasured)/\(total)")
            case .partial:
                language.text("Süreç listesi eksik, \(total) kayıt okunabildi\(prior)",
                              "Incomplete process list, \(processes) found\(prior)")
            case .unavailable:
                language.text("Süreç listesi okunamadı\(prior)", "Process list unavailable\(prior)")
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
            case .refreshing: language.text("Simülatör envanteri doğrulanıyor", "Verifying the simulator list")
            case .stale: language.text("Simülatörlerde son doğrulanan envanter gösteriliyor", "Showing the last verified simulator list")
            case .unavailable: language.text("Simülatör envanteri okunamadı", "Simulator list unavailable")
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
                    Text(language.text("İş veya proje ara", "Search work or projects"))
                        .foregroundStyle(palette.secondary)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                TextField("", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .accessibilityLabel(language.text("İş gruplarında ara", "Find in work groups"))
                    .help(language.text("Grup, doğrulanmış proje ve iş adlarında ara", "Search group names, projects, jobs or process IDs"))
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
                .accessibilityLabel(language.text("Aramayı temizle", "Clear search"))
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
            Button(language.text("Proje klasörü ekle", "Add project folder"), systemImage: "plus", action: addProject)
            if !projectNames.isEmpty {
                Divider()
                ForEach(projectNames.indices, id: \.self) { index in
                    let name = projectNames[index]
                    Button(language.text("\(name) klasörünü kaldır", "Remove \(name)"), systemImage: "minus") {
                        removeProject(index)
                    }
                }
            }
        } label: {
            Label(language.text("Proje klasörleri", "Project folders"), systemImage: "folder.badge.plus")
                .fixedSize()
        }
        .accessibilityLabel(language.text("Proje klasörleri", "Project folders"))
        .help(language.text("İzlenecek proje klasörleri", "Project folders to monitor"))
        .fixedSize()
    }

    private var searchedGroups: [AssessedGroup] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return (reading?.groups ?? []).filter { WorkSearch.match($0.group, term, language) != nil }
    }

    private var visibleGroups: [AssessedGroup] {
        searchedGroups.filter { !currentProcessList || scope.includes($0) }.sorted { order.precedes($0, $1, in: language) }
    }

    private func preservingOrder(in groups: [AssessedGroup], ids: Set<String>) -> Bool {
        awayFromTop || !expanded.isDisjoint(with: ids) || focusedGroup.map(ids.contains) == true
            || (!selectedForClosure.isEmpty && groups.contains { item in
                item.closeRequest(in: language).map { selectedForClosure[$0.id] != nil } == true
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
                                    matchContext: WorkSearch.match(item.group, query, language),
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
            .accessibilityLabel(language.text("İş grupları", "Work groups"))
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
                Button(language.text("Süzgeçleri temizle", "Clear filters")) {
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
        if reading == nil { return language.text("İlk süreç ölçümü bekleniyor", "Waiting for the first process sample") }
        if !query.isEmpty { return language.text("Aramayla eşleşen iş grubu bulunamadı", "No work groups match your search") }
        if scope != .all {
            return currentProcessList ? scope.emptyTitle(in: language)
                : language.text("Son ölçümde bu süzgeçle eşleşen iş yok", "No work groups matched this filter in the last sample")
        }
        return language.text("İş grubu okunamadı", "Work groups unavailable")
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
    var language: AppLanguage = .turkish
    @FocusedValue(\.dashboardSearch) private var find

    var body: some Commands {
        CommandGroup(after: .textEditing) {
            Button(language.text("İş gruplarında ara", "Find in work groups")) { find?() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(find == nil)
        }
    }
}

private enum GroupOrder: CaseIterable, Identifiable {
    case memory, growth, cpu

    var id: Self { self }
    func label(in language: AppLanguage) -> String {
        switch self {
        case .memory: return language.text("RAM’e göre", "By RAM")
        case .growth: return language.text("RAM artışı", "RAM growth")
        case .cpu: return language.text("CPU’ya göre", "By CPU")
        }
    }

    func precedes(_ first: AssessedGroup, _ second: AssessedGroup, in language: AppLanguage) -> Bool {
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
        let nameOrder = first.group.name.compare(second.group.name, options: [.caseInsensitive, .numeric], locale: language.locale)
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

    func title(in language: AppLanguage) -> String {
        switch self {
        case .all: return language.text("Tümü", "All")
        case .active: return language.text("Etkin işler", "Active work")
        case .closing: return language.text("Kapatma adayları", "Closing candidates")
        case .uncertain: return language.text("Yeni veya belirsiz", "New or uncertain")
        case .system: return language.text("Sistem", "System")
        }
    }

    func emptyTitle(in language: AppLanguage) -> String {
        switch self {
        case .all: return language.text("İş grubu okunamadı", "Work groups unavailable")
        case .active: return language.text("Doğrulanmış etkin iş yok", "No verified active work")
        case .closing: return language.text("Kapatmayı düşünebileceğiniz grup yok", "No candidates to consider closing")
        case .uncertain: return language.text("Yeni veya belirsiz iş grubu yok", "No new or uncertain work groups")
        case .system: return language.text("Sistem grubu okunamadı", "System groups unavailable")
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
