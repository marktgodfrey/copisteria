import XCTest
@testable import CopisteriaNative

final class NativeSongTitleTests: XCTestCase {
    private func box(_ text: String, _ x: Double, _ y: Double, _ height: Double) -> LyricTextBox {
        LyricTextBox(text: text, box: [x, y, x + 24, y + height], confidence: 0.96)
    }

    func testChoosesLargestRowAboveFirstStaffAndDropsTrailingNumber() {
        let boxes = [
            box("PART", 20, 10, 8), box("I", 50, 10, 8),
            box("Do", 20, 30, 20), box("Not", 50, 30, 20), box("I", 85, 30, 20),
            box("Love", 105, 30, 20), box("Thee,", 155, 30, 20), box("O", 205, 30, 20),
            box("My", 230, 30, 20), box("Lord?", 260, 30, 20), box("42", 315, 30, 20),
            box("Smith", 20, 65, 9), box("C.M.", 95, 65, 9),
            box("lyrics", 20, 130, 11),
        ]
        XCTAssertEqual(NativeSongTitle.select(from: boxes, firstStaffY: 115), "Do Not I Love Thee, O My Lord?")
    }

    func testKeepsInternalNumbersAndPunctuation() {
        let boxes = [box("Praise", 10, 20, 20), box("No.", 70, 20, 20), box("2", 110, 20, 20), box("Now", 130, 20, 20)]
        XCTAssertEqual(NativeSongTitle.select(from: boxes, firstStaffY: 100), "Praise No. 2 Now")
        XCTAssertEqual(NativeSongTitle.select(from: [box("Psalm", 10, 20, 20), box("23", 40, 20, 20)], firstStaffY: 100), "Psalm 23")
        XCTAssertEqual(NativeSongTitle.select(from: [box("106", 0, 20, 20), box("Amazing", 100, 20, 20), box("Grace", 130, 20, 20)], firstStaffY: 100), "Amazing Grace")
    }

    func testReturnsNilForUncertainOrNoLettersAndEscapesMusicXML() {
        XCTAssertNil(NativeSongTitle.select(from: [box("123", 10, 10, 20)], firstStaffY: 100))
        XCTAssertNil(NativeSongTitle.select(from: [LyricTextBox(text: "Title", box: [10, 10, 30, 30], confidence: 0.2)], firstStaffY: 100))
        let xml = #"<score-partwise version="4.0"><part-list/></score-partwise>"#
        XCTAssertTrue(NativeSongTitle.addingWorkTitle("A & B <C>", to: xml).contains("<work><work-title>A &amp; B &lt;C&gt;</work-title></work>"))
    }
}
