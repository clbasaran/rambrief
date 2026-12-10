import XCTest
@testable import BellekCore

final class CloseReviewPlanTests: XCTestCase {
    func testSearchScopedSelectionReplacesPreviouslyHiddenTargets() {
        let app = CloseRequest(target: identity(201), name: "Safari")
        let python = CloseRequest(
            target: .process(pid: 202, startedAt: .distantPast, executable: "/usr/bin/python3"),
            name: "Python"
        )

        var selection = CloseReviewPlan.selection(from: [app])
        XCTAssertNotNil(selection[app.id])
        selection = CloseReviewPlan.selection(from: [python])

        let review = CloseReviewPlan(selected: Array(selection.values), current: [app, python], inScope: [python.id])
        XCTAssertEqual(review.requests, [python])
        XCTAssertTrue(review.outsideScope.isEmpty)
    }

    func testManualSelectionMarksFilterHiddenTargetAndUsesActualHostName() {
        let host = identity(301)
        let selected = CloseRequest(target: host, name: "ChatGPT", context: "PID 301", displayGroup: "Codex")
        let refreshed = CloseRequest(
            target: host, name: "ChatGPT", context: "PID 301", caution: "Derleme devam ediyor", displayGroup: "Codex"
        )
        let visible = CloseRequest(target: identity(302), name: "Safari")
        var review = CloseReviewPlan(
            selected: [selected, visible], current: [refreshed, visible], inScope: [visible.id]
        )

        XCTAssertEqual(review.outsideScope, [host])
        XCTAssertTrue(review.missing.isEmpty)
        XCTAssertEqual(review.requests.first(where: { $0.id == host }), refreshed)
        XCTAssertEqual(review.requests.first(where: { $0.id == host })?.name, "ChatGPT")
        XCTAssertEqual(review.requests.first(where: { $0.id == host })?.displayGroup, "Codex")

        review.remove(host)
        XCTAssertEqual(review.requests, [visible])
    }

    private func identity(_ pid: Int32) -> CloseTarget {
        .application(pid: pid, startedAt: .distantPast)
    }
}
