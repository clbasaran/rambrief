import BellekCore
import Foundation

enum WorkSearch {
    // nil = no match, empty = the group itself, otherwise show the matching child.
    static func match(_ group: GroupObservation, _ query: String, _ language: AppLanguage) -> String? {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return "" }
        let digits = term.lowercased().hasPrefix("pid ") ? String(term.dropFirst(4)).trimmingCharacters(in: .whitespaces) : term
        let numeric = !digits.isEmpty && digits.allSatisfy(\.isNumber)
        let pid = Int32(digits)
        if numeric && pid == nil { return nil }
        func contains(_ value: String) -> Bool {
            value.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], locale: language.locale) != nil
        }
        if !numeric && ([group.name, group.subtitle ?? "", group.closeDisplayName ?? ""] + group.projectNames).contains(where: contains) { return "" }
        switch group.closeTarget {
        case let .application(root, _), let .process(root, _, _):
            if pid == root { return "" }
        case let .simulator(id, _, _, _):
            if !numeric && contains(id.uuidString) { return "" }
        case nil: break
        }
        func find(_ members: [GroupMember]) -> GroupMember? {
            for member in members {
                if numeric ? member.pid == pid : contains(member.name) { return member }
                if let child = find(member.children) { return child }
            }
            return nil
        }
        guard let child = find(group.members) else { return nil }
        let label = child.name + (child.pid.map { " · PID \($0)" } ?? "")
        guard group.closeTarget != nil else { return label }
        let target = group.closeDisplayName ?? group.name
        return label + language.text(" → Kapatma hedefi: \(target)", " → Close target: \(target)")
    }
}

enum GrowthNotice {
    case system, missing, changed, waiting

    static func reason(_ items: [AssessedGroup]) -> Self? {
        guard !items.isEmpty, !items.contains(where: { $0.memoryChange?.basis == .comparable }) else { return nil }
        let groups = items.filter { $0.group.kind != .system }
        if groups.isEmpty { return .system }
        if groups.contains(where: { $0.memoryChange?.basis == .membershipChanged }) { return .changed }
        if groups.contains(where: { $0.group.footprint == nil || $0.group.inaccessibleCount > 0 || $0.memoryChange?.basis == .unverified || $0.group.memberIdentities?.isEmpty != false }) { return .missing }
        return .waiting
    }

    func text(_ language: AppLanguage) -> String {
        switch self {
        case .system: language.text("Sistem grupları için RAM artışı hesaplanmıyor", "RAM growth is not tracked for system groups")
        case .missing: language.text("RAM ölçümü veya süreç kimliği eksik", "Missing RAM readings or process identities")
        case .changed: language.text("Grup üyeleri değiştiği için RAM artışı karşılaştırılamıyor", "Group membership changed, so RAM growth can’t be compared")
        case .waiting: language.text("RAM değişimi için en az 15 sn kesintisiz ölçüm gerekiyor", "RAM change needs at least 15 seconds of continuous readings")
        }
    }
}
