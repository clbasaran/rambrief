import Foundation
import Testing
@testable import BellekCore

struct RecommendationTests {
    private let clock = Date(timeIntervalSinceReferenceDate: 100_000)

    @Test func currentTestOutranksAgeAndFirstSample() {
        var engine = RecommendationEngine()
        let group = simulator(age: 15 * 3_600, active: "Bu cihazda XCTest çalışıyor")
        let result = assess(group, at: 0, with: &engine)
        #expect(result.action == .keepOpen)
        #expect(result.reason == "Bu cihazda XCTest çalışıyor")
    }

    @Test func quietNewDeviceShouldSettle() {
        var engine = RecommendationEngine()
        let result = assess(simulator(age: 120), at: 0, with: &engine)
        #expect(result.action == .wait)
        #expect(result.reason.contains("2 dakika önce"))
    }

    @Test func englishReadsNewDeviceAdviceInItsSelectedLanguage() {
        let result = AppLanguage.$current.withValue(.english) {
            var engine = RecommendationEngine()
            return assess(simulator(age: 60), at: 0, with: &engine)
        }
        #expect(result.action == .wait)
        #expect(result.reason == "Started 1 minute ago. Readings are still settling")
        #expect(result.action.title(in: .english) == "Wait")
    }

    @Test func olderSimulatorNeedsContinuousQuietSamples() {
        var engine = RecommendationEngine()
        let group = simulator(age: 15 * 3_600)
        #expect(assess(group, at: 0, with: &engine).action == .uncertain)
        for second in stride(from: 3, to: 120, by: 3) {
            _ = assess(group, at: second, with: &engine)
        }
        let result = assess(group, at: 120, with: &engine)
        #expect(result.action == .considerClosing)
        #expect(result.reason.contains("2 dakikadır"))
    }

    @Test func ambiguousDestinationBlocksIdleAdvice() {
        var engine = RecommendationEngine()
        let result = assess(simulator(age: 4_000, uncertainty: "Derlemenin hedef cihazı doğrulanamadı"), at: 0, with: &engine)
        #expect(result.action == .uncertain)
        #expect(result.reason.contains("hedef cihazı"))
    }

    @Test func sleepOrMissingSamplesRestartsQuietTime() {
        var engine = RecommendationEngine()
        let group = simulator(age: 4_000)
        for second in stride(from: 0, through: 117, by: 3) {
            _ = assess(group, at: second, with: &engine)
        }
        #expect(assess(group, at: 1_200, with: &engine).action == .uncertain)
        engine.reset()
        #expect(assess(group, at: 1_203, with: &engine).action == .uncertain)
    }

    @Test func oneMissedSampleRestartsQuietTime() {
        var engine = RecommendationEngine()
        let group = simulator(age: 4_000)
        for second in stride(from: 0, through: 117, by: 3) {
            _ = assess(group, at: second, with: &engine)
        }
        #expect(assess(group, at: 123, with: &engine).action == .uncertain)
    }

    @Test func incarnationCannotInheritQuietTime() {
        var engine = RecommendationEngine()
        let group = simulator(age: 4_000)
        for second in stride(from: 0, through: 120, by: 3) {
            _ = assess(group, at: second, with: &engine)
        }
        #expect(assess(simulator(age: 5_000), at: 123, with: &engine).action == .uncertain)
    }

    @Test func oneCpuSpikeDoesNotChangeAdvice() {
        var engine = RecommendationEngine()
        let quiet = simulator(age: 4_000)
        for second in stride(from: 0, through: 120, by: 3) {
            _ = assess(quiet, at: second, with: &engine)
        }
        let busy = simulator(age: 4_000, cpu: 24)
        #expect(assess(busy, at: 123, with: &engine).action == .considerClosing)
        #expect(assess(busy, at: 126, with: &engine).action == .uncertain)
    }

    @Test func missingCpuDoesNotCreateAnAlarmBeforeIdleAssessment() {
        var engine = RecommendationEngine()
        let group = simulator(age: 2_400, cpu: nil)
        let result = engine.assess([group], pressure: .normal, date: clock, uptime: 100)
        #expect(result.first?.recommendation.action == .noAction)
    }

    @Test func incompleteCpuCannotCountAsQuietObservation() {
        var engine = RecommendationEngine()
        let quiet = simulator(age: 4_000)
        for second in stride(from: 0, through: 120, by: 3) {
            _ = assess(quiet, at: second, with: &engine)
        }
        let incomplete = simulator(age: 4_000, cpu: nil)
        #expect(assess(incomplete, at: 123, with: &engine).action == .uncertain)
        #expect(assess(quiet, at: 126, with: &engine).action == .uncertain)
    }

    @Test func quietSimulatorIsNotAnActionItemUnderNormalPressure() {
        var engine = RecommendationEngine()
        let group = simulator(age: 4_000)
        for second in stride(from: 0, through: 120, by: 3) {
            let result = engine.assess(
                [group], pressure: .normal, date: clock.addingTimeInterval(Double(second)), uptime: Double(second)
            )
            #expect(result.first?.recommendation.action == .noAction)
        }
    }

    @Test func basicApplicationHasNoAlarmUnderNormalPressure() {
        var engine = RecommendationEngine()
        let app = GroupObservation(id: "editor", kind: .application, name: "Editör")
        let result = engine.assess([app], pressure: .normal, date: clock, uptime: 100)
        #expect(result.first?.recommendation.action == .noAction)
    }

    @Test func periodicBurstsAreNotQuietButOneSpikeIsTolerated() {
        for interval in [1, 2, 100] {
            var engine = RecommendationEngine()
            var result = assess(simulator(age: 54_000), at: 0, with: &engine)
            for i in 1...40 {
                let high = (i - 1) % interval == 0
                result = assess(simulator(age: 54_000, cpu: high ? 95 : 0.1), at: i * 3, with: &engine)
            }
            #expect(result.action == (interval == 100 ? .considerClosing : .uncertain))
            #expect(result.repeatedActivity == (interval != 100))
        }
    }

    private func simulator(
        age: TimeInterval, cpu: Double? = 0.2, active: String? = nil, uncertainty: String? = nil
    ) -> GroupObservation {
        GroupObservation(
            id: "device:1", kind: .simulator, name: "iPhone",
            cpu: cpu, startedAt: clock.addingTimeInterval(-age), activeReason: active,
            uncertainty: uncertainty, idleEligible: true
        )
    }

    private func assess(_ group: GroupObservation, at seconds: Int, with engine: inout RecommendationEngine) -> Recommendation {
        engine.assess(
            [group], pressure: .warning, date: clock.addingTimeInterval(Double(seconds)),
            uptime: 10_000 + Double(seconds)
        )[0].recommendation
    }
}
