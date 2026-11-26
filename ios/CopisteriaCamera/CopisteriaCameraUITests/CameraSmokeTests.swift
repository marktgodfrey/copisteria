import XCTest

@MainActor
final class CameraSmokeTests: XCTestCase {
    func testCropCanCancelScanAndRestoreOriginalImage() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launch()
        app.buttons["trySample"].tap()
        XCTAssertTrue(app.staticTexts["scanSummary"].waitForExistence(timeout: 90))
        app.swipeUp()
        let dimensions = app.staticTexts["scanDimensions"]
        XCTAssertTrue(dimensions.waitForExistence(timeout: 5))
        let originalDimensions = dimensions.label
        let originalSummary = app.staticTexts["scanSummary"].label

        func openCrop() {
            let crop = app.buttons["cropImage"]
            for _ in 0..<5 where !crop.isHittable { app.swipeDown() }
            XCTAssertTrue(crop.isHittable)
            crop.tap()
            XCTAssertTrue(app.buttons["applyCrop"].waitForExistence(timeout: 5))
        }
        func shrinkCrop() {
            let handle = app.descendants(matching: .any)["cropTopLeft"].firstMatch
            XCTAssertTrue(handle.waitForExistence(timeout: 5))
            let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 55, dy: 65)))
        }

        openCrop()
        shrinkCrop()
        let selection = app.descendants(matching: .any)["cropSelection"].firstMatch
        let selectedSize = selection.value as? String
        let center = selection.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.press(forDuration: 0.1, thenDragTo: center.withOffset(CGVector(dx: -30, dy: -40)))
        let movedCenter = selection.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        movedCenter.press(forDuration: 0.1, thenDragTo: movedCenter.withOffset(CGVector(dx: 80, dy: 100)))
        XCTAssertEqual(selection.value as? String, selectedSize, "Moving against the image edge must preserve the crop size.")
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Crop selection before recognition"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["cancelCrop"].tap()
        XCTAssertTrue(app.buttons["cropImage"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["scanSummary"].label, originalSummary)
        XCTAssertEqual(dimensions.label, originalDimensions, "Cancel must keep the previous scan.")

        openCrop()
        shrinkCrop()
        app.buttons["applyCrop"].tap()
        XCTAssertTrue(app.staticTexts["scanSummary"].waitForExistence(timeout: 90))
        app.swipeUp()
        XCTAssertNotEqual(dimensions.label, originalDimensions, "Recognition must use the cropped pixels.")
        let croppedDimensions = dimensions.label.split(separator: " ")
        let fullDimensions = originalDimensions.split(separator: " ")
        XCTAssertLessThan(Int(String(croppedDimensions[1].filter(\.isNumber))) ?? 0,
                          Int(String(fullDimensions[1].filter(\.isNumber))) ?? 0)
        XCTAssertLessThan(Int(String(croppedDimensions[3].filter(\.isNumber))) ?? 0,
                          Int(String(fullDimensions[3].filter(\.isNumber))) ?? 0)

        openCrop()
        app.buttons["resetCrop"].tap()
        app.buttons["applyCrop"].tap()
        XCTAssertTrue(app.staticTexts["scanSummary"].waitForExistence(timeout: 90))
        app.swipeUp()
        XCTAssertEqual(dimensions.label, originalDimensions, "Reset must restore the original, not just the last crop.")
        XCTAssertTrue(app.buttons["shareReport"].exists)
    }

    func testBundledPageRunsNativeDetectorAndShowsReport() {
        let app = XCUIApplication()
        app.launch()
        let sample = app.buttons["trySample"]
        XCTAssertTrue(sample.waitForExistence(timeout: 10))
        sample.tap()

        let summary = app.staticTexts["scanSummary"]
        XCTAssertTrue(summary.waitForExistence(timeout: 60), "The bundled models must load and scan without an error alert.")
        let count = Int(summary.label.split(separator: " ").first ?? "") ?? 0
        XCTAssertGreaterThan(count, 0, "The music sample should contain recognized symbols.")
        // The overlay and JSON action come from the completed native result, not a placeholder.
        app.swipeUp()
        XCTAssertTrue(app.buttons["shareReport"].waitForExistence(timeout: 5))
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Native sample scan"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testBundledPageCreatesOnDeviceSacredHarpScore() {
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launch()
        app.buttons["trySample"].tap()
        XCTAssertTrue(app.staticTexts["scanSummary"].waitForExistence(timeout: 90))
        let sacredHarp = app.buttons["sacredHarp"]
        XCTAssertTrue(sacredHarp.waitForExistence(timeout: 5))
        XCTAssertEqual(sacredHarp.label, "FaSoLaMify")
        for _ in 0..<4 where !sacredHarp.isHittable { app.swipeDown() }
        let readingStarted = Date()
        sacredHarp.tap()
        XCTAssertTrue(app.staticTexts["sacredHarpSummary"].waitForExistence(timeout: 240), "The entire detector, layout, evidence, decoder and arranger must run locally.")
        let readingTiming = XCTAttachment(string: String(format: "Tap to displayed score: %.2f seconds", Date().timeIntervalSince(readingStarted)))
        readingTiming.name = "Score reading and display time"
        readingTiming.lifetime = .keepAlways
        add(readingTiming)
        XCTAssertGreaterThan(app.frame.width, app.frame.height, "Sacred Harp opens in landscape.")
        // Match the simulated hardware to the requested interface orientation so
        // XCTest captures the entire landscape framebuffer rather than a portrait crop.
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.staticTexts["songTitle"].label.contains("Do Not I Love Thee"), "Use the title recognized above the original score.")
        XCTAssertTrue(app.staticTexts["sacredHarpSummary"].label.contains("8 scanned staves, 4 scanned systems"), "Opening lines must keep each pair of staves in one system.")
        XCTAssertTrue(app.staticTexts["sacredHarpSummary"].label.hasPrefix("1 of "))
        let measureCount = (app.staticTexts["sacredHarpSummary"].value as? String)?.split(separator: " ").first.flatMap { Int($0) } ?? 0
        XCTAssertGreaterThan(measureCount, 5, "Use the spare horizontal space for additional measures.")
        XCTAssertTrue(app.buttons["shareSacredHarp"].exists)
        app.buttons["Score details"].tap()
        let lyrics = app.staticTexts["sacredHarpLyrics"]
        XCTAssertTrue(lyrics.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(Int(lyrics.label.split(separator: " ").first ?? "") ?? 0, 0, "The bundled scan should produce lyrics in the engraving.")
        XCTAssertFalse(app.staticTexts["sacredHarpLyricExtendersWarning"].exists, "The renderer must preserve the sample's lyric extenders.")
        app.buttons["dismissScoreDetails"].tap()
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "On-device Sacred Harp engraving"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.scrollViews["sacredHarpScore"].swipeUp()
        let nextSystem = expectation(for: NSPredicate(format: "label BEGINSWITH %@", "2 of"), evaluatedWith: app.staticTexts["sacredHarpSummary"])
        wait(for: [nextSystem], timeout: 5)
        app.scrollViews.firstMatch.swipeUp()
        XCTAssertTrue(app.staticTexts["songTitle"].isHittable, "Keep the title visible while paging through larger systems.")
        let lyricScreenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        lyricScreenshot.name = "Sacred Harp lyric detail"
        lyricScreenshot.lifetime = .keepAlways
        add(lyricScreenshot)
        app.buttons["backToScan"].tap()
        XCTAssertTrue(app.buttons["sacredHarp"].waitForExistence(timeout: 5), "Back navigation keeps the scanned page.")
        app.buttons["sacredHarp"].tap()
        XCTAssertTrue(app.staticTexts["sacredHarpSummary"].waitForExistence(timeout: 15), "Reopening the page should reuse the completed score without another recognition run.")
        XCTAssertTrue(app.buttons["shareSacredHarp"].exists, "Cached scores must still recreate their export files.")
    }
}
