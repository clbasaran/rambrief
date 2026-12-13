import AppKit
import BellekCore
import SwiftUI

struct WorkCloseControl {
    var selection: Binding<Bool>?
    var enabled = false
    var stopsProcess = false
    var identity: String?
    var unavailableReason: String?
}

struct WorkRow: View {
    let item: AssessedGroup
    let sampledAt: Date?
    let live: Bool
    let expanded: Bool
    let selected: Bool
    let palette: ConsolePalette
    let closeControl: WorkCloseControl?
    var matchContext: String? = nil
    let onFocus: (Bool) -> Void
    let toggle: () -> Void

    @Environment(\.appLanguage) private var language
    @FocusState private var focused: Bool
    @FocusState private var closeFocused: Bool
    @State private var hovered = false

    private var group: GroupObservation { item.group }
    private var rowFocused: Bool { focused || closeFocused }
    private var closeSlotWidth: CGFloat { closeControl == nil ? 0 : 30 }
    private var showsRecommendation: Bool {
        group.kind != .system && item.recommendation.action != .noAction
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if let closeControl {
                    closeSelection(closeControl)
                        .frame(width: closeSlotWidth)
                }
                disclosure
            }

            if expanded {
                details
                    .transition(.opacity)
            }
        }
        .onChange(of: rowFocused) { _, newValue in onFocus(newValue) }
        .onDisappear { if rowFocused { onFocus(false) } }
    }

    private var disclosure: some View {
        Button(action: toggle) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "chevron.right")
                    .font(DashboardType.badge)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .foregroundStyle(palette.secondary)
                    .frame(width: 12)
                    .accessibilityHidden(true)

                WorkIcon(icon: group.icon, palette: palette)
                description
                metrics
            }
            .padding(.horizontal, DashboardLayout.rowInset)
            .padding(.vertical, 7)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkRowButtonStyle(palette: palette, selected: selected, hovered: hovered, focused: focused))
        .focused($focused)
        .onHover { hovered = $0 }
        .accessibilityLabel(group.name)
        .accessibilityValue(spokenDetails)
        .accessibilityHint(expanded ? language.text("Ayrıntıları gizler", "Hides details")
            : language.text("Gözlemleri ve alt süreçleri gösterir", "Shows observations and child processes"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private func closeSelection(_ control: WorkCloseControl) -> some View {
        if let selection = control.selection {
            let identity = control.identity ?? group.name
            let action = control.stopsProcess ? language.text("Durdurmak üzere seç", "Select to stop")
                : language.text("Kapatmak üzere seç", "Select to close")
            Toggle("\(action) — \(identity)", isOn: selection)
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(!control.enabled)
                .focused($closeFocused)
                .help(control.enabled ? action
                    : language.text("Güncel ve tam süreç ölçümü bekleniyor", "Waiting for a current, complete process sample"))
        } else if let reason = control.unavailableReason {
            Image(systemName: "minus.circle")
                .foregroundStyle(palette.secondary)
                .accessibilityLabel(language.text("\(group.name) seçilemiyor", "\(group.name) cannot be selected"))
                .accessibilityValue(reason)
                .help(reason)
        } else {
            Color.clear
                .frame(height: 1)
                .accessibilityHidden(true)
        }
    }

    private var description: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(group.name)
                .font(DashboardType.workTitle)
                .lineLimit(2)
            if showsRecommendation {
                decisionLine
                    .opacity(live ? 1 : 0)
                    .accessibilityHidden(!live)
            } else if group.kind == .system {
                reasonText
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let context {
                Text(context)
                    .font(DashboardType.annotation)
                    .foregroundStyle(palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var decisionLine: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                status
                reasonText.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 3) {
                status
                reasonText.fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var reasonText: some View {
        Text(reason)
            .font(DashboardType.body)
            .foregroundStyle(palette.ink)
    }

    private var status: some View {
        let action = item.recommendation.action
        return Label(action.title(in: language), systemImage: action.symbol)
            .font(DashboardType.badge)
            .foregroundStyle(statusColor(action))
            .fixedSize()
    }

    private func statusColor(_ action: RecommendationAction) -> Color {
        if action.isDecision { return palette.decision }
        return action == .keepOpen ? palette.trace : palette.secondary
    }

    private var reason: String {
        if group.kind == .system {
            return group.evidence.first ?? language.text("macOS tarafından yönetilen süreçler", "Processes managed by macOS")
        }
        return item.recommendation.reason
    }

    private var context: String? {
        var pieces = [matchContext?.isEmpty == false ? matchContext : nil, group.subtitle].compactMap { $0 }
        if group.kind == .simulator, let started = group.startedAt,
           (!live || item.recommendation.action != .wait),
           let sampledAt, let age = DashboardFormat.uptime(started: started, sampled: sampledAt, language: language) {
            pieces.append(age)
        }
        let otherProjects = group.projectNames.filter { $0 != group.subtitle && $0 != group.name }
        pieces.append(contentsOf: otherProjects.prefix(2))
        if otherProjects.count > 2 {
            let remaining = otherProjects.count - 2
            pieces.append(language.text("\(remaining) proje daha", remaining == 1 ? "1 more project" : "\(remaining) more projects"))
        }
        if !showsRecommendation && group.kind != .system {
            if let job = group.members.first(where: { $0.id.hasPrefix("job:") })?.name { pieces.append(job) }
            if pieces.isEmpty, let total = group.coverage?.total, total > 0 {
                pieces.append(language.text("\(total) süreç", total == 1 ? "1 process" : "\(total) processes"))
            }
        }
        return pieces.isEmpty ? nil : pieces.joined(separator: ", ")
    }

    private var ramCoverage: MetricCoverage? {
        group.coverage.map { MetricCoverage(measured: $0.ramMeasured, total: $0.total) }
    }

    private var cpuCoverage: MetricCoverage? {
        group.coverage.map { MetricCoverage(measured: $0.cpuMeasured, total: $0.total) }
    }

    private var memoryChange: String? {
        if group.kind == .system { return nil }
        guard let change = item.memoryChange else { return nil }
        switch change.basis {
        case .comparable:
            return "\(DashboardFormat.delta(change.bytes, language: language)) / \(DashboardFormat.span(change.observedFor, language: language))"
        case .membershipChanged: return language.text("Grup üyeliği değişti", "Membership changed")
        case .unverified: return language.text("Süreçler karşılaştırılamadı", "Not comparable")
        }
    }

    private var metrics: some View {
        HStack(alignment: .top, spacing: DashboardLayout.metricGap) {
            WorkMetric(
                value: DashboardFormat.memory(group.footprint, language: language),
                label: "RAM",
                width: DashboardLayout.memoryColumn,
                palette: palette,
                coverage: ramCoverage,
                estimated: true,
                note: memoryChange
            )
            .help(language.text("Yaklaşık fiziksel bellek ayak izi ve gözlem süresindeki değişim", "Approximate physical memory footprint and change over the observation period"))
            WorkMetric(
                value: DashboardFormat.cpu(group.cpu, language: language),
                label: "CPU",
                width: DashboardLayout.cpuColumn,
                palette: palette,
                coverage: cpuCoverage
            )
            .help(language.text("Yüzde 100 bir işlemci çekirdeğine karşılık gelir", "100% corresponds to one processor core"))
        }
    }

    private var spokenDetails: String {
        let unavailable = language.text("ölçülemedi", "unavailable")
        let memory = DashboardFormat.memory(group.footprint, language: language) ?? unavailable
        let cpu = DashboardFormat.cpu(group.cpu, language: language) ?? unavailable
        return [
            live ? nil : language.text("Son ölçüm", "Last sample"),
            context,
            live && showsRecommendation ? item.recommendation.action.title(in: language) : nil,
            (live && showsRecommendation) || group.kind == .system ? reason : nil,
            language.text("Yaklaşık RAM \(memory)", "Approximate RAM \(memory)"),
            ramCoverage?.spoken(in: language),
            memoryChange.map { language.text("RAM değişimi \($0)", "RAM change \($0)") },
            language.text("Tek mantıksal çekirdeğe göre CPU \(cpu)", "CPU relative to one logical core \(cpu)"),
            cpuCoverage?.spoken(in: language),
            expanded ? language.text("Ayrıntılar açık", "Details expanded") : language.text("Ayrıntılar kapalı", "Details collapsed")
        ].compactMap { $0 }.joined(separator: ". ")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            let change = item.memoryChange
            let eligibility = closeControl?.unavailableReason
            if !group.evidence.isEmpty || group.inaccessibleCount > 0 || group.uncertainty != nil
                || eligibility != nil || change?.basis == .membershipChanged {
                VStack(alignment: .leading, spacing: 6) {
                    Text(live ? language.text("Gözlemler", "Observations")
                         : language.text("Son ölçümdeki gözlemler", "Observations from the last sample"))
                        .font(DashboardType.section)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(Array(group.evidence.enumerated()), id: \.offset) { _, evidence in
                        observation(evidence)
                    }
                    if let uncertainty = group.uncertainty, !group.evidence.contains(uncertainty),
                       uncertainty != item.recommendation.reason {
                        observation(uncertainty)
                    }
                    if group.inaccessibleCount > 0 {
                        let count = group.inaccessibleCount
                        let processes = count == 1 ? "1 process" : "\(count) processes"
                        observation(language.text("\(count) sürecin fiziksel bellek ayak izi ölçülemedi",
                                                  "Physical memory footprint unavailable for \(processes)"))
                    }
                    if let cpuCoverage, cpuCoverage.partial {
                        observation(language.text("CPU ölçümü \(cpuCoverage.measured) / \(cpuCoverage.total) süreçte var",
                                                  "CPU measurement coverage \(cpuCoverage.measured)/\(cpuCoverage.total)"))
                    }
                    if let change, change.basis == .membershipChanged {
                        let interval = DashboardFormat.span(change.observedFor, language: language)
                        let delta = DashboardFormat.delta(change.bytes, language: language)
                        observation(language.text("Grubun süreçleri değişti. \(interval) içinde toplam RAM değişimi \(delta)",
                                                  "Group membership changed. Total RAM change over \(interval) was \(delta)."))
                    }
                    if let eligibility { observation(eligibility) }
                }
            }
            if group.members.isEmpty {
                Text(language.text("Bu grupta süreç ayrıntısı okunamadı", "Process details unavailable for this group"))
                    .font(DashboardType.body)
                    .foregroundStyle(palette.secondary)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    Text(language.text("Alt süreçler", "Child processes"))
                        .font(DashboardType.section)
                        .accessibilityAddTraits(.isHeader)
                    LazyVStack(spacing: 0) {
                        ForEach(group.members) { member in
                            WorkMember(member: member, palette: palette)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, DashboardLayout.detailInset + closeSlotWidth)
        .padding(.trailing, DashboardLayout.rowInset)
        .padding(.vertical, 11)
        .background(palette.detail)
        .overlay(alignment: .top) { DashboardRule(palette: palette) }
    }

    private func observation(_ evidence: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: "minus")
                .accessibilityHidden(true)
            Text(evidence)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(DashboardType.body)
        .foregroundStyle(palette.secondary)
    }
}

private struct WorkRowButtonStyle: ButtonStyle {
    let palette: ConsolePalette
    let selected: Bool
    let hovered: Bool
    let focused: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                if configuration.isPressed || selected {
                    palette.selection
                } else if hovered {
                    palette.hover
                }
            }
            .overlay {
                Rectangle()
                    .strokeBorder(focused ? palette.focus : Color.clear, lineWidth: 2)
                    .allowsHitTesting(false)
            }
    }
}

private struct WorkMember: View {
    let member: GroupMember
    let palette: ConsolePalette
    var depth = 0
    @Environment(\.appLanguage) private var language

    var body: some View {
        DashboardRule(palette: palette)
        HStack(spacing: 7) {
            VStack(alignment: .leading, spacing: 2) {
                Text(member.name)
                    .font(member.children.isEmpty ? DashboardType.body : DashboardType.body.weight(.semibold))
                if let detail = member.detail {
                    Text(detail)
                        .font(DashboardType.annotation)
                        .foregroundStyle(palette.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: DashboardLayout.metricGap) {
                WorkMetric(value: DashboardFormat.memory(member.footprint, language: language), label: "RAM",
                           width: DashboardLayout.memoryColumn, palette: palette,
                           coverage: member.coverage.map { MetricCoverage(measured: $0.ramMeasured, total: $0.total) },
                           compact: true)
                WorkMetric(value: DashboardFormat.cpu(member.cpu, language: language), label: "CPU",
                           width: DashboardLayout.cpuColumn, palette: palette,
                           coverage: member.coverage.map { MetricCoverage(measured: $0.cpuMeasured, total: $0.total) },
                           compact: true)
            }
        }
        .padding(.leading, CGFloat(min(depth, 5)) * 13)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        ForEach(member.children) { child in
            WorkMember(member: child, palette: palette, depth: depth + 1)
        }
    }
}

private struct MetricCoverage {
    let measured: Int
    let total: Int

    var partial: Bool { total > 0 && measured < total }
    func spoken(in language: AppLanguage) -> String? {
        partial ? language.text("\(total) süreçten \(measured) tanesi ölçüldü", "Process coverage \(measured) of \(total)") : nil
    }
}

private struct WorkMetric: View {
    let value: String?
    let label: String
    let width: CGFloat
    let palette: ConsolePalette
    var coverage: MetricCoverage?
    var estimated = false
    var note: String?
    var compact = false
    @Environment(\.appLanguage) private var language

    private var unavailable: String { language.text("Ölçülemedi", "Unavailable") }

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(value ?? unavailable)
                .font(value == nil ? DashboardType.annotation : compact ? DashboardType.smallReading : DashboardType.reading)
                .monospacedDigit()
                .foregroundStyle(value == nil ? palette.secondary : palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if let coverage, coverage.partial {
                let caption = value == nil ? label : language.text("Kısmi \(label)", "Partial \(label)")
                annotation("\(caption) \(coverage.measured)/\(coverage.total)")
            }
            if let note { annotation(note) }
        }
        .frame(width: width, alignment: .trailing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(estimated ? language.text("Yaklaşık \(label)", "Approximate \(label)") : label)
        .accessibilityValue([value ?? unavailable, coverage?.spoken(in: language), note].compactMap { $0 }.joined(separator: ". "))
    }

    private func annotation(_ text: String) -> some View {
        Text(text)
            .font(DashboardType.badge)
            .monospacedDigit()
            .foregroundStyle(palette.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }
}

private struct WorkIcon: View {
    let icon: GroupIcon
    let palette: ConsolePalette

    var body: some View {
        Group {
            if case let .application(identifier, executable) = icon,
               let appIcon = ApplicationIcons.icon(identifier: identifier, executable: executable) {
                Image(nsImage: appIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: icon.symbol)
                    .font(DashboardType.section)
                    .foregroundStyle(palette.secondary)
            }
        }
        .frame(width: DashboardLayout.workIcon, height: DashboardLayout.workIcon)
        .accessibilityHidden(true)
    }
}

@MainActor
private enum ApplicationIcons {
    private final class Lookup {
        let image: NSImage?

        init(_ image: NSImage?) { self.image = image }
    }

    private static let cache: NSCache<NSString, Lookup> = {
        let cache = NSCache<NSString, Lookup>()
        cache.countLimit = 64
        return cache
    }()

    static func icon(identifier: String?, executable: String?) -> NSImage? {
        guard let key = identifier ?? executable else { return nil }
        if let result = cache.object(forKey: key as NSString) { return result.image }
        let workspace = NSWorkspace.shared
        var url = identifier.flatMap { workspace.urlForApplication(withBundleIdentifier: $0) }
        if url == nil, let executable, let range = executable.range(of: ".app/") {
            let bundle = String(executable[..<range.upperBound].dropLast())
            url = URL(fileURLWithPath: bundle, isDirectory: true)
        }
        let image = url.map { workspace.icon(forFile: $0.path) }
        cache.setObject(Lookup(image), forKey: key as NSString)
        return image
    }
}

private extension GroupIcon {
    var symbol: String {
        switch self {
        case .application: return "app"
        case .simulator: return "iphone"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .video: return "film"
        case .terminal: return "terminal"
        case .system: return "gearshape.2"
        }
    }
}

private extension RecommendationAction {
    var isDecision: Bool { self == .wait || self == .considerClosing }

    var symbol: String {
        switch self {
        case .keepOpen: return "pin"
        case .wait: return "clock"
        case .uncertain: return "questionmark.circle"
        case .considerClosing: return "exclamationmark.triangle"
        case .noAction: return "checkmark"
        }
    }
}
