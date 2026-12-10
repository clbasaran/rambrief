import Foundation
import Testing
@testable import BellekCore

struct ResourceTrendTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000)

    @Test func highlightsMeasuredGrowthAndSwapTraffic() throws {
        var tracker = ResourceTrendTracker()
        var result: ResourceTrends?
        for second in stride(from: 0, through: 60, by: 3) {
            result = tracker.observe(
                [group(bytes: 100 + UInt64(second * 10))],
                memory: memory(swapIn: UInt64(second), swapOut: UInt64(second * 2)),
                uptime: Double(second)
            )
        }
        let measured = try #require(result)
        #expect(measured.groups["editor"]?.bytes == 600)
        #expect(measured.groups["editor"]?.observedFor == 60)
        #expect(measured.groups["editor"]?.basis == .comparable)
        #expect(measured.swap?.inBytes == 60)
        #expect(measured.swap?.outBytes == 120)
    }

    @Test func separatesMembershipMovementFromComparableGrowth() {
        var tracker = ResourceTrendTracker()
        let editor = ProcessIdentity(pid: 50, startedAt: start)
        let worker = ProcessIdentity(pid: 51, startedAt: start.addingTimeInterval(18))
        for second in stride(from: 0, through: 15, by: 3) {
            _ = tracker.observe([group(bytes: 500, members: [editor])], memory: nil, uptime: Double(second))
        }
        let expanded = tracker.observe([group(bytes: 700, members: [editor, worker])], memory: nil, uptime: 18)
        #expect(expanded.groups["editor"]?.basis == .membershipChanged)
        #expect(expanded.groups["editor"]?.bytes == 200)

        var latest = expanded
        for second in stride(from: 21, through: 78, by: 3) {
            latest = tracker.observe([group(bytes: 710, members: [editor, worker])], memory: nil, uptime: Double(second))
        }
        #expect(latest.groups["editor"]?.basis == .comparable)

        let unverified = tracker.observe([group(bytes: 720, members: [])], memory: nil, uptime: 81)
        #expect(unverified.groups["editor"]?.basis == .unverified)
    }

    @Test func doesNotTreatMissingDataOrPIDReuseAsGrowth() {
        var tracker = ResourceTrendTracker()
        for second in stride(from: 0, through: 15, by: 3) {
            _ = tracker.observe([group(bytes: 500)], memory: memory(), uptime: Double(second))
        }
        let partial = tracker.observe([group(bytes: 600, inaccessible: 1)], memory: nil, uptime: 18)
        #expect(partial.groups.isEmpty)
        #expect(partial.swap == nil)
        let recovered = tracker.observe([group(bytes: 800)], memory: memory(), uptime: 21)
        #expect(recovered.groups.isEmpty)
        for second in stride(from: 24, through: 36, by: 3) {
            _ = tracker.observe([group(bytes: 800)], memory: memory(), uptime: Double(second))
        }
        let replaced = tracker.observe(
            [group(bytes: 2_000, startedAt: start.addingTimeInterval(100))],
            memory: memory(), uptime: 39
        )
        #expect(replaced.groups.isEmpty)
    }

    @Test func observationsCannotBridgeSleepMissedSamplesOrSwapCounterResets() {
        var tracker = ResourceTrendTracker()
        for second in stride(from: 0, through: 18, by: 3) {
            _ = tracker.observe([group(bytes: 20)], memory: memory(swapIn: 500), uptime: Double(second))
        }
        let counterReset = tracker.observe([group(bytes: 30)], memory: memory(swapIn: 30), uptime: 21)
        #expect(counterReset.swap == nil)
        #expect(counterReset.groups["editor"]?.bytes == 10)
        let missed = tracker.observe([group(bytes: 40)], memory: memory(), uptime: 27)
        #expect(missed.groups.isEmpty)
        let sleeping = tracker.observe([group(bytes: 30)], memory: memory(), uptime: 30, suspended: true)
        #expect(sleeping.groups.isEmpty)
        #expect(sleeping.swap == nil)
    }

    private func group(bytes: UInt64, inaccessible: Int = 0, startedAt: Date? = nil, members: Set<ProcessIdentity>? = nil) -> GroupObservation {
        GroupObservation(
            id: "editor", kind: .application, name: "Editör", footprint: bytes,
            inaccessibleCount: inaccessible, startedAt: startedAt ?? start,
            memberIdentities: members ?? [ProcessIdentity(pid: 50, startedAt: startedAt ?? start)]
        )
    }

    private func memory(swapIn: UInt64 = 0, swapOut: UInt64 = 0) -> SystemMemoryDetails {
        SystemMemoryDetails(
            usedEstimate: 0, wiredBytes: 0, fileBackedBytes: 0, swapInBytes: swapIn, swapOutBytes: swapOut
        )
    }
}
