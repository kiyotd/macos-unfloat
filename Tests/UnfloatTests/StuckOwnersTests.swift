import Carbon.HIToolbox
import XCTest
@testable import Unfloat

final class StuckOwnersTests: XCTestCase {
    private let here = CGRect(x: 0, y: 0, width: 800, height: 600)
    private let elsewhere = CGRect(x: 2000, y: 0, width: 800, height: 600)

    /// Windows 1 and 2 are on all desktops, and window 6 is a sheet.
    private func owners(_ windows: [(id: CGWindowID, pid: pid_t, frame: CGRect)], target: CGWindowID) -> [pid_t] {
        Fixer.stuckOwners(in: windows.map { Fixer.Window(id: $0.id, pid: $0.pid, frame: $0.frame) }, target: target,
                          isSheet: { $0.id == 6 }, isOnAllDesktops: { [1, 2].contains($0) })
    }

    func testAllDesktopsWindowsCoveringTheTargetAreStuck() {
        XCTAssertEqual(owners([(1, 10, here), (2, 11, here), (3, 20, here)], target: 3), [10, 11])
    }
    func testWindowOfTheSameAppOnAnotherDisplayIsIgnored() {
        XCTAssertEqual(owners([(4, 20, elsewhere), (1, 10, here), (3, 20, here)], target: 3), [10])
    }
    func testTargetOnAllDesktopsCanBeCoveredToo() {
        XCTAssertEqual(owners([(1, 10, here), (2, 20, here)], target: 2), [10])
    }
    func testFrontmostTargetIsFine() {
        XCTAssertEqual(owners([(3, 20, here), (1, 10, here)], target: 3), [])
    }
    func testWindowsThatDoNotOverlapAreFine() {
        XCTAssertEqual(owners([(1, 10, elsewhere), (3, 20, here)], target: 3), [])
    }
    func testRegularWindowInBetweenMeansTheTargetWasNotRaised() {
        XCTAssertEqual(owners([(1, 10, here), (5, 30, here), (3, 20, here)], target: 3), [])
    }
    func testSheetBehindTheStuckWindowIsSkipped() {
        XCTAssertEqual(owners([(1, 10, here), (6, 20, here), (3, 20, here)], target: 3), [10])
    }
    func testRegularWindowOfTheSameAppInBetweenMeansTheTargetWasNotRaised() {
        XCTAssertEqual(owners([(1, 10, here), (7, 20, here), (3, 20, here)], target: 3), [])
    }
    func testAnotherWindowOfTheAppInFrontMeansTheTargetWasNotRaised() {
        XCTAssertEqual(owners([(6, 20, here), (1, 10, here), (3, 20, here)], target: 3), [])
    }

    func testProbeInFrontOfItsBaseMeansABadSpace() {
        XCTAssertEqual(Fixer.isBad(probe: 7, base: 8, in: [9, 7, 8]), true)
        XCTAssertEqual(Fixer.isBad(probe: 7, base: 8, in: [8, 9, 7]), false)
    }
    func testMissingWindowMeansTheSpaceWasNotTested() {
        XCTAssertNil(Fixer.isBad(probe: 7, base: 8, in: [8]))
        XCTAssertNil(Fixer.isBad(probe: 7, base: 8, in: [7]))
    }
    func testOnlyReleasingCmdEndsAnAppSwitch() throws {
        func flagsChanged(_ key: Int, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                           context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(key)))
        }
        XCTAssertTrue(Fixer.isCommandRelease(try flagsChanged(kVK_Command, [])))
        XCTAssertFalse(Fixer.isCommandRelease(try flagsChanged(kVK_Command, .command)))
        XCTAssertFalse(Fixer.isCommandRelease(try flagsChanged(kVK_Shift, [])))
    }
    func testOnlyASwitchRightAfterTheInputIsAPick() {
        let input = Date()
        XCTAssertTrue(Fixer.isPick(input: input, activation: input + 0.35))
        XCTAssertFalse(Fixer.isPick(input: input, activation: input - 0.05))
        XCTAssertFalse(Fixer.isPick(input: input, activation: input + 1))
    }
    func testOnlyAHealthyResultClearsABadSpace() {
        // 1 is healthy now, 2 was not tested, 3 is newly bad, and 4 no longer exists.
        XCTAssertEqual(Fixer.updated([1, 2, 4], with: [1: false, 3: true, 5: false], existing: [1, 2, 3, 5, 6]), [2, 3])
    }
}
