import Foundation

public struct CloseReviewPlan: Sendable {
    public private(set) var requests: [CloseRequest]
    public private(set) var missing: Set<CloseTarget>
    public private(set) var outsideScope: Set<CloseTarget>

    public init(selected: [CloseRequest], current: [CloseRequest], inScope: Set<CloseTarget>) {
        let latest = Self.selection(from: current)
        let unique = Self.selection(from: selected)
        requests = unique.values.map { latest[$0.id] ?? $0 }.sorted {
            let byName = $0.name.localizedStandardCompare($1.name)
            return byName == .orderedSame
                ? ($0.context ?? "").localizedStandardCompare($1.context ?? "") == .orderedAscending
                : byName == .orderedAscending
        }
        missing = Set(unique.keys.filter { latest[$0] == nil })
        outsideScope = Set(unique.keys).subtracting(inScope)
    }

    public static func selection(from requests: [CloseRequest]) -> [CloseTarget: CloseRequest] {
        Dictionary(requests.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public mutating func remove(_ target: CloseTarget) {
        requests.removeAll { $0.id == target }
        missing.remove(target)
        outsideScope.remove(target)
    }
}
