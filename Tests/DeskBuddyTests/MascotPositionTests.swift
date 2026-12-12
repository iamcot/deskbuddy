import XCTest
@testable import DeskBuddy

final class MascotPositionTests: XCTestCase {
    func testDetachedScreenAndBubble() {
        let main = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let left = CGRect(x: -1280, y: 0, width: 1280, height: 720)
        let pet = CGRect(x: -300, y: 80, width: 180, height: 180)
        XCTAssertTrue(MascotPanel.reachable(pet, screens: [main, left]))
        XCTAssertFalse(MascotPanel.reachable(pet, screens: [main]))
        let bubbleOnly = CGRect(x: 600, y: -220, width: 180, height: 480)
        XCTAssertFalse(MascotPanel.reachable(bubbleOnly, screens: [main]))
        XCTAssertTrue(MascotPanel.reachable(CGRect(x: 600, y: 700, width: 180, height: 480), screens: [main]))
    }
}
