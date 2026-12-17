import XCTest
@testable import Unfloat

final class VisitTests: XCTestCase {
    /// Runs a visit in which the Spaces in `failing` can't be reached.
    private func visit(_ route: [String], home: [String], failing: Set<String>) -> (visited: [String], ok: Bool?) {
        var visited: [String] = [], result: Bool?
        MissionControl.visit(route.map { ("D", $0) }, home: home.map { ("D", $0) },
                             go: { stop, done in visited.append(stop.spaceUUID); done(!failing.contains(stop.spaceUUID)) },
                             done: { result = $0 })
        return (visited, result)
    }

    func testVisitsEverySpaceAndComesHome() {
        let r = visit(["3", "5"], home: ["1"], failing: [])
        XCTAssertEqual(r.visited, ["3", "5", "1"])
        XCTAssertEqual(r.ok, true)
    }
    func testFailureSkipsTheRestButStillComesHome() {
        let r = visit(["3", "5", "6"], home: ["1", "2"], failing: ["5"])
        XCTAssertEqual(r.visited, ["3", "5", "1", "2"])
        XCTAssertEqual(r.ok, false)
    }
    func testFailureOnTheWayHomeStillTriesTheOtherDisplay() {
        let r = visit(["3"], home: ["1", "2"], failing: ["1"])
        XCTAssertEqual(r.visited, ["3", "1", "2"])
        XCTAssertEqual(r.ok, false)
    }
}
